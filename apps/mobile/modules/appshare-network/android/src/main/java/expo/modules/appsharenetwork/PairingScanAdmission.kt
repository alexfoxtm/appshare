package expo.modules.appsharenetwork

import java.util.concurrent.Executor
import java.util.concurrent.RejectedExecutionException
import sill.protocol.NetError

/** Shares the coordinator lock so revocation wins before admission or cancels the exact attempt. */
internal class PairingScanAdmission(private val admissions: Executor) {
  data class Target(val coordinator: PairingCoordinator, val label: String?)

  val lock = Any()
  private var module: Any? = null
  private var active: Lease? = null

  fun replaceModule(owner: Any) = synchronized(lock) {
    if (module !== owner) {
      module = owner
      active?.retire("superseded")
    }
  }

  fun removeModule(owner: Any) = synchronized(lock) {
    if (module === owner) {
      module = null
      active?.retire("cancelled")
    }
  }

  fun cancelAll(coordinator: PairingCoordinator, reason: String) = synchronized(lock) {
    active?.retire(reason)
    coordinator.cancelAll(reason)
  }

  fun provider(owner: Any, prepare: (peer: String) -> Target) = PairingScanProvider { update ->
    synchronized(lock) {
      if (module !== owner) throw NetError("cancelled")
      if (active != null) throw NetError("busy")
      Lease(prepare, update).also { active = it }
    }
  }

  private inner class Lease(
    private val prepare: (peer: String) -> Target,
    private val update: (PairingScanUpdate) -> Unit,
  ) : PairingScanAttempt {
    private var pending: NetworkPairInvite? = null
    private var attempt: Long? = null
    private var coordinator: PairingCoordinator? = null

    override fun start(invite: NetworkPairInvite) {
      synchronized(lock) {
        if (active !== this || pending != null || attempt != null) {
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
      if (!synchronized(lock) { pending === invite }) return
      val target = try {
        prepare(invite.nodeID)
      } catch (error: Exception) {
        failPending(invite, PairingCodes.failure(error))
        return
      }
      synchronized(lock) {
        if (pending !== invite) return
        pending = null
        coordinator = target.coordinator
        target.coordinator.startScanner(invite, target.label, ::publish)
      }
    }

    private fun failPending(invite: NetworkPairInvite, reason: String) = synchronized(lock) {
      if (pending === invite) retire(reason)
    }

    override fun answer(attempt: Long, matches: Boolean) {
      synchronized(lock) {
        if (active !== this || this.attempt != attempt) return
        val target = checkNotNull(coordinator)
        if (matches) target.accept(attempt) else target.decline(attempt)
      }
    }

    override fun cancel() = synchronized(lock) { retire("cancelled") }

    fun retire(reason: String) {
      if (active !== this) return
      val admitted = attempt
      if (admitted != null) {
        coordinator?.cancel(admitted, reason)
      } else {
        pending?.close()
        pending = null
        publish(PairingScanUpdate.Failed(null, reason))
      }
    }

    private fun publish(next: PairingScanUpdate) {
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
