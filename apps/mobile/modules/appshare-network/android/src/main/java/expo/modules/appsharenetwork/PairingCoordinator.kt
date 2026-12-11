package expo.modules.appsharenetwork

import sill.protocol.PairComparison
import sill.protocol.PairResult
import sill.protocol.PairedMac
import java.util.concurrent.Executor
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/** The UI-safe pairing state. No secret, token, URL or key material. */
data class PairingState(
  val phase: String = IDLE,
  val code: String? = null,
  val mac: String? = null,
  val error: String? = null,
) {
  fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
    "phase" to phase,
    "code" to code,
    "mac" to mac,
    "error" to error,
  ).filterValues { it != null }

  companion object {
    const val IDLE = "idle"
    const val WAITING = "waiting"
    const val COMPARING = "comparing"
    const val FAILED = "failed"
    const val SUCCEEDED = "succeeded"
  }
}

/** One deadline source for an attempt; a test can fire it by hand. */
fun interface DeadlineScheduler {
  fun schedule(delayMs: Long, task: () -> Unit): AutoCloseable

  companion object {
    private val timer = Executors.newSingleThreadScheduledExecutor { runnable ->
      Thread(runnable, "appshare-pairing-timer").apply { isDaemon = true }
    }

    val default = DeadlineScheduler { delayMs, task ->
      val future = timer.schedule(task, delayMs, TimeUnit.MILLISECONDS)
      AutoCloseable { future.cancel(false) }
    }
  }
}

/**
 * The single active pairing attempt.
 *
 * One lock is the ownership boundary: start, the comparison answer, cancel,
 * deadline and the verified save all take it. [commit] checks the attempt is
 * still current, seals the person's answer, performs the durable save and
 * publishes success before releasing it, so a cancel either wins completely
 * (no save) or loses completely (success is already out). The worker never
 * holds the lock during TLS or the host exchange.
 */
class PairingCoordinator(
  private val executor: Executor,
  private val exchange: (NetworkPairInvite, (PairComparison) -> Unit, (PairedMac) -> Unit) -> PairResult,
  private val persist: (PairedMac) -> Unit,
  private val publish: (PairingState) -> Unit,
  private val now: () -> Long = System::currentTimeMillis,
  private val deadlineMs: Long = COMPARE_DEADLINE_MS,
  private val schedule: DeadlineScheduler = DeadlineScheduler.default,
  /** Where the person's answer is written; never the JS thread and never [executor]. */
  private val answers: Executor = Executor { it.run() },
) {
  private val lock = Any()
  private var generation = 0L
  private var current: Attempt? = null
  private var state = PairingState()

  fun snapshot(): PairingState = synchronized(lock) { state }

  /**
   * Starts one attempt from a natively scanned invite. [selectedPeer] is the
   * Mac the person chose in the native screen; a different node in the code is
   * refused. The invite's expiry bounds the held offer. Returns false when the
   * attempt was refused before any dial.
   */
  fun start(invite: NetworkPairInvite, selectedPeer: String?, label: String?): Boolean {
    val attempt: Attempt
    synchronized(lock) {
      if (invite.isExpired(now())) {
        invite.close()
        setState(PairingState(PairingState.FAILED, error = "expired"))
        return false
      }
      if (selectedPeer != null && invite.nodeID != selectedPeer) {
        invite.close()
        setState(PairingState(PairingState.FAILED, error = "peer-mismatch"))
        return false
      }
      current?.cancelLocked("superseded")
      attempt = Attempt(++generation, invite, label ?: selectedPeer ?: invite.nodeID)
      current = attempt
      setState(PairingState(PairingState.WAITING, mac = attempt.label))
      attempt.deadline = schedule.schedule(deadlineMs) { onDeadline(attempt) }
    }
    executor.execute { run(attempt) }
    return true
  }

  /** The person's Codes Match. Writes on the attempt's socket; false when too late. */
  fun accept(): Boolean {
    val line = synchronized(lock) {
      val attempt = current ?: return false
      if (attempt.settled) return false
      attempt.line ?: return false
    }
    answers.execute { line.accept() }
    return true
  }

  /** The person's Don't Match. Closes the attempt's connection; false when too late. */
  fun decline(): Boolean {
    val line = synchronized(lock) {
      val attempt = current ?: return false
      if (attempt.settled) return false
      attempt.line ?: return false
    }
    answers.execute { line.decline() }
    return true
  }

  /** Cancels the one active attempt, if any. */
  fun cancel(): Boolean = synchronized(lock) {
    val attempt = current ?: return false
    attempt.cancelLocked("cancelled")
    true
  }

  /** Removes one saved Mac, cancelling an attempt for the same node first. */
  fun forget(peer: String, remove: () -> Boolean): Map<String, Any?> = synchronized(lock) {
    if (current?.invite?.nodeID == peer) current?.cancelLocked("cancelled")
    try {
      if (remove()) linkedMapOf("ok" to true) else linkedMapOf("ok" to false, "error" to "storage")
    } catch (_: Exception) {
      linkedMapOf("ok" to false, "error" to "storage")
    }
  }

  /** Cancels any attempt, clears the records and forgets the key. */
  fun reset(clear: () -> Boolean, forgetKey: () -> Boolean): Map<String, Any?> = synchronized(lock) {
    current?.cancelLocked("cancelled")
    val cleared = try { clear() } catch (_: Exception) { false }
    val keyGone = try { forgetKey() } catch (_: Exception) { false }
    if (cleared && keyGone) {
      linkedMapOf("ok" to true)
    } else {
      linkedMapOf("ok" to false, "error" to "storage")
    }
  }

  private fun run(attempt: Attempt) {
    synchronized(lock) {
      // A superseded attempt may still sit in the executor queue.
      if (current !== attempt || attempt.settled) return
    }
    try {
      val result = exchange(attempt.invite, attempt::onComparison, attempt::commit)
      attempt.finish(result)
    } catch (error: Throwable) {
      attempt.fail(error)
    } finally {
      attempt.invite.close()
    }
  }

  private fun onDeadline(attempt: Attempt) {
    synchronized(lock) {
      if (current !== attempt || attempt.settled) return
      attempt.settled = true
      current = null
      attempt.deadline = null
      attempt.line?.decline()
      setState(PairingState(PairingState.FAILED, mac = attempt.label, error = "timeout"))
    }
  }

  /** Caller holds [lock]. Publishes inside the fence so state and storage agree. */
  private fun setState(next: PairingState) {
    state = next
    publish(next)
  }

  private inner class Attempt(
    val id: Long,
    val invite: NetworkPairInvite,
    val label: String,
  ) {
    var line: PairComparison? = null
    var settled = false
    var deadline: AutoCloseable? = null

    fun onComparison(next: PairComparison) {
      synchronized(lock) {
        if (current !== this || settled) {
          next.decline()
          return
        }
        line = next
        setState(PairingState(PairingState.COMPARING, code = next.code, mac = label))
      }
    }

    /** Runs inside the one-use redemption, after the Mac's proof checked. */
    fun commit(mac: PairedMac) {
      synchronized(lock) {
        if (current !== this || settled) throw AttemptCancelled()
        val shown = line
        if (shown != null && !shown.seal()) {
          settled = true
          current = null
          deadline?.close()
          deadline = null
          setState(PairingState(PairingState.FAILED, mac = label, error = "declined"))
          throw AttemptCancelled()
        }
        try {
          persist(mac)
        } catch (error: Exception) {
          settled = true
          current = null
          deadline?.close()
          deadline = null
          val code = if (error is IllegalArgumentException && error.message == "identity-mismatch") {
            "identity-mismatch"
          } else {
            "storage"
          }
          setState(PairingState(PairingState.FAILED, mac = label, error = code))
          throw error
        }
        settled = true
        current = null
        deadline?.close()
        deadline = null
        setState(PairingState(PairingState.SUCCEEDED, mac = label))
      }
    }

    fun finish(result: PairResult) {
      synchronized(lock) {
        if (current !== this || settled) return
        line?.let {
          it.seal()
          it.decline()
        }
        settled = true
        current = null
        deadline?.close()
        deadline = null
        setState(PairingState(PairingState.FAILED, mac = label, error = PairingCodes.refusal(result)))
      }
    }

    fun fail(error: Throwable) {
      synchronized(lock) {
        if (current !== this || settled) return
        line?.decline()
        settled = true
        current = null
        deadline?.close()
        deadline = null
        setState(PairingState(PairingState.FAILED, mac = label, error = PairingCodes.failure(error)))
      }
    }

    fun cancelLocked(reason: String) {
      if (settled) return
      settled = true
      current = null
      deadline?.close()
      deadline = null
      line?.decline()
      setState(PairingState(PairingState.FAILED, mac = label, error = reason))
    }
  }

  companion object {
    /**
     * One deadline for the whole attempt: bridge wait, TLS and the Mac's
     * 75 s hold for both comparison votes (Pairing.COMPARE_REPLY_MS).
     */
    const val COMPARE_DEADLINE_MS = 120_000L
  }
}
