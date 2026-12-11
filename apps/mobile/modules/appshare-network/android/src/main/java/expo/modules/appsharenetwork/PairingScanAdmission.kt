package expo.modules.appsharenetwork

import java.util.concurrent.Executor
import java.util.concurrent.RejectedExecutionException
import sill.protocol.NetError

internal class PairingScanAdmission(
  private val admissions: Executor,
  /** Process-owned serial queue. Enqueuing a vote or cancellation never runs it inline. */
  private val actions: Executor,
) {
  data class Target(val coordinator: PairingCoordinator, val label: String?)

  val lock = Any()
  // The UI only takes this monitor. The coordinator may take it while holding lock,
  // but storage, transport, preparation and coordinator calls never run under leases.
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

  fun cancelAll(coordinator: PairingCoordinator, reason: String) = synchronized(lock) {
    retireBeforeAdmission(reason)
    coordinator.cancelAll(reason)
  }

  fun forget(coordinator: PairingCoordinator, peer: String, remove: () -> Boolean) =
    synchronized(lock) {
      retireBeforeAdmission("forgotten", peer)
      coordinator.forget(peer, remove)
    }

  fun reset(coordinator: PairingCoordinator, clear: () -> Boolean, forgetKey: () -> Boolean) =
    synchronized(lock) {
      retireBeforeAdmission("reset")
      coordinator.reset(clear, forgetKey)
    }

  private fun retireBeforeAdmission(reason: String, peer: String? = null) = synchronized(leases) {
    active?.let { lease ->
      if (peer == null || lease.peer == peer) lease.retirePendingLocked(reason)
    }
  }

  fun provider(owner: Any, prepare: (peer: String) -> Target) = PairingScanProvider { peer, update ->
    synchronized(leases) {
      if (module !== owner) throw NetError("cancelled")
      if (active != null) throw NetError("busy")
      Lease(peer, prepare, update).also { active = it }
    }
  }

  private inner class Lease(
    var peer: String?,
    private val prepare: (peer: String) -> Target,
    private val update: (PairingScanUpdate) -> Unit,
  ) : PairingScanAttempt {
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
        prepare(invite.nodeID)
      } catch (error: Exception) {
        failPending(invite, PairingCodes.failure(error))
        return
      }
      synchronized(lock) {
        synchronized(leases) {
          if (pending !== invite) return
          pending = null
          coordinator = target.coordinator
        }
        target.coordinator.startScanner(invite, target.label, ::publish)
      }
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

    fun cancelLocked(reason: String) {
      if (active !== this) return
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
        synchronized(lock) {
          val (target, id) = synchronized(leases) {
            if (active !== this) return@execute
            val target = coordinator ?: return@execute
            val id = attempt ?: return@execute
            target to id
          }
          action(target, id)
        }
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
