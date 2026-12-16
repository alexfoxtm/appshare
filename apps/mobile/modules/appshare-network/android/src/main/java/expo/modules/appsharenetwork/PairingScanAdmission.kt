package expo.modules.appsharenetwork

import java.util.concurrent.Executor
import java.util.concurrent.RejectedExecutionException
import sill.protocol.NetError

internal class PairingScanAdmission(
  private val admissions: Executor,
  /** Process-owned serial queue. Enqueuing a vote or cancellation never runs it inline. */
  private val actions: Executor,
) {
  // The UI and Forget only take this monitor. The coordinator may take it while holding its own
  // lock, but storage, transport, preparation and coordinator calls never run under leases.
  private val leases = Any()
  private var module: Any? = null
  private var active: Lease? = null

  fun replaceModule(owner: Any) = synchronized(leases) {
    if (module !== owner) {
      module = owner
      active?.cancelLocked("superseded")
    }
  }

  fun removeModule(owner: Any) = synchronized(leases) {
    if (module === owner) {
      module = null
      active?.cancelLocked("cancelled")
    }
  }

  /**
   * The pairing that runs now, for a Forget that has not been validated yet. Calling the result
   * ends exactly that pairing, never one opened later. Safe under the store lock.
   */
  fun capture(): () -> Unit {
    val lease = synchronized(leases) { active } ?: return {}
    return { synchronized(leases) { lease.cancelLocked("forgotten") } }
  }

  fun cancelAll(coordinator: PairingCoordinator, reason: String): Boolean {
    retire(reason)
    return coordinator.cancelAll(reason)
  }

  fun forget(coordinator: PairingCoordinator, peer: String, remove: () -> Boolean): Map<String, Any?> {
    retire("forgotten", peer)
    return coordinator.forget(peer, remove)
  }

  /** Refused once Home saves the Macs: its rows and Wi-Fi pairings depend on the same key. */
  fun reset(coordinator: PairingCoordinator, clear: () -> Boolean, forgetKey: () -> Boolean): Map<String, Any?> {
    if (coordinator.savesToHome) return PairingCodes.failureMap(NetworkCallPolicy.NOT_ALLOWED)
    retire("reset")
    return coordinator.reset(clear, forgetKey)
  }

  private fun retire(reason: String, peer: String? = null) = synchronized(leases) {
    active?.let { lease ->
      if (peer == null || lease.peer == peer) {
        lease.gate.revoke(reason)
        lease.retirePendingLocked(reason)
      }
    }
  }

  fun provider(owner: Any, prepare: () -> PairingCoordinator) = PairingScanProvider { peer, update ->
    synchronized(leases) {
      if (module !== owner) throw NetError("cancelled")
      // This phone is busy, not the Mac: a separate code keeps the two causes apart.
      if (active != null) throw NetError("phone-busy")
      Lease(peer, prepare, update).also { active = it }
    }
  }

  private inner class Lease(
    var peer: String?,
    private val prepare: () -> PairingCoordinator,
    private val update: (PairingScanUpdate) -> Unit,
  ) : PairingScanAttempt {
    val gate = AttemptGate()
    private var pending: NetworkPairInvite? = null
    private var attempt: Long? = null
    private var coordinator: PairingCoordinator? = null

    override fun identifyPeer(peer: String): Boolean = synchronized(leases) {
      if (active !== this || (this.peer != null && this.peer != peer)) return false
      this.peer = peer
      true
    }

    override fun start(invite: NetworkPairInvite) {
      synchronized(leases) {
        if (active !== this || peer != invite.nodeID || pending != null || coordinator != null) {
          invite.close()
          return
        }
        pending = invite
      }
      try {
        admissions.execute { admit(invite) }
      } catch (_: RejectedExecutionException) {
        failPending(invite, "pairing-unavailable")
      }
    }

    private fun admit(invite: NetworkPairInvite) {
      if (!synchronized(leases) { pending === invite }) return
      val target = try {
        prepare()
      } catch (error: Exception) {
        failPending(invite, PairingCodes.failure(error))
        return
      }
      synchronized(leases) {
        if (pending !== invite) return
        pending = null
        coordinator = target
      }
      // A cancel from here on finds the gate, whether or not the coordinator knows the attempt yet.
      target.startScanner(invite, gate, ::publish)
    }

    private fun failPending(invite: NetworkPairInvite, reason: String) = synchronized(leases) {
      if (pending === invite) retirePendingLocked(reason)
    }

    override fun answer(attempt: Long, matches: Boolean) {
      onAdmitted { target, id ->
        if (id != attempt) return@onAdmitted
        if (matches) target.accept(id) else target.decline(id)
      }
    }

    override fun cancel() = synchronized(leases) { cancelLocked("cancelled") }

    /** Nothing can be saved once this returns, unless the save had already won. */
    fun cancelLocked(reason: String) {
      if (active !== this) return
      gate.revoke(reason)
      if (coordinator == null) retirePendingLocked(reason)
      else onAdmitted { target, id -> target.cancel(id, reason) }
    }

    fun retirePendingLocked(reason: String) {
      if (coordinator != null) return
      pending?.close()
      pending = null
      publishLocked(PairingScanUpdate.Failed(null, reason))
    }

    private fun onAdmitted(action: (PairingCoordinator, Long) -> Unit) {
      actions.execute {
        val (target, id) = synchronized(leases) {
          if (active !== this) return@execute
          val target = coordinator ?: return@execute
          val id = attempt ?: return@execute
          target to id
        }
        action(target, id)
      }
    }

    private fun publish(next: PairingScanUpdate) = synchronized(leases) { publishLocked(next) }

    // The sink only enqueues delivery. Keeping that enqueue under leases preserves publication order.
    private fun publishLocked(next: PairingScanUpdate) {
      if (active !== this) return
      when (next) {
        is PairingScanUpdate.Admitted -> attempt = next.attempt
        is PairingScanUpdate.Compare -> Unit
        is PairingScanUpdate.Saved, is PairingScanUpdate.Failed -> {
          active = null
          coordinator = null
        }
      }
      update(next)
    }
  }
}
