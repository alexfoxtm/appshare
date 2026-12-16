package expo.modules.appsharenetwork

import sill.protocol.DeviceIdentity
import sill.protocol.NetBridge
import sill.protocol.PairComparison
import sill.protocol.PairResult
import sill.protocol.PairedMac
import java.net.Socket
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CompletionStage
import java.util.concurrent.Executor
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.TimeUnit

/** The UI-safe pairing state. No secret, token, URL or key material. */
data class PairingState(
  val phase: String = IDLE,
  val code: String? = null,
  val mac: String? = null,
  val error: String? = null,
  /** The attempt this state belongs to; answers carry it back. */
  val attempt: Long? = null,
) {
  fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
    "phase" to phase,
    "code" to code,
    "mac" to mac,
    "error" to error,
    "attempt" to attempt,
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
 * What one exchange may touch while it runs. Every call re-checks ownership
 * under the coordinator lock, so an exchange that outlived a cancel can never
 * mint a key, keep a socket, or send a proof.
 */
interface AttemptIo {
  val settlement: CompletionStage<Unit>

  /** Time left before this attempt's one deadline, at least 1 ms. */
  fun dialTimeoutMs(): Long

  fun attachBridge(bridge: NetBridge)

  fun attachSocket(socket: Socket)

  fun requireActive(): AttemptActive

  /** Creates the device key only if this attempt is still the owner. */
  fun mintIdentity(): DeviceIdentity
}

/** Marker: [AttemptIo.requireActive] returned, so the caller still owns the attempt. */
class AttemptActive internal constructor()

/**
 * The single active pairing attempt.
 *
 * One lock is the ownership boundary: start, the comparison answer, cancel,
 * deadline and the verified save all take it. Every published state carries
 * its attempt id, and every answer carries one back, so a tap on an old card
 * cannot accept, decline or cancel a newer attempt.
 *
 * A decision is recorded under the lock before the caller is told `true`;
 * [Attempt.commit] checks it before sealing and saving, so a decline that was
 * acknowledged always vetoes a grant that arrives afterwards. The worker
 * never holds the lock during TLS or the host exchange.
 */
class PairingCoordinator(
  private val executor: Executor,
  private val exchange: (NetworkPairInvite, (PairComparison) -> Unit, (PairedMac) -> Unit, AttemptIo) -> PairResult,
  private val persist: (PairedMac) -> Unit,
  private val identity: () -> DeviceIdentity,
  private val publish: (PairingState) -> Unit,
  private val releaseBridge: (NetBridge) -> Unit = { it.wipe() },
  private val now: () -> Long = System::currentTimeMillis,
  private val deadlineMs: Long = ATTEMPT_DEADLINE_MS,
  private val schedule: DeadlineScheduler = DeadlineScheduler.default,
  /** Where the answer's socket write runs; never the JS thread and never [executor]. */
  private val answers: Executor = Executor { it.run() },
  private val lock: Any = Any(),
) {
  private var generation = 0L
  private var current: Attempt? = null
  private var state = PairingState()

  fun snapshot(): PairingState = synchronized(lock) { state }

  /**
   * Starts one attempt from a natively scanned invite after the person chose
   * [selectedPeer] and consented. An expired invite or a different node is
   * refused without changing the current attempt or its visible state.
   */
  fun start(invite: NetworkPairInvite, selectedPeer: String, label: String?): Boolean =
    start(invite, selectedPeer, label, scanner = null)

  internal fun startScanner(
    invite: NetworkPairInvite,
    label: String?,
    scanner: (PairingScanUpdate) -> Unit,
  ) {
    start(invite, invite.nodeID, label, scanner)
  }

  private fun start(
    invite: NetworkPairInvite,
    selectedPeer: String,
    label: String?,
    scanner: ((PairingScanUpdate) -> Unit)?,
  ): Boolean {
    val attempt: Attempt
    synchronized(lock) {
      if (invite.isExpired(now()) || invite.nodeID != selectedPeer) {
        invite.close()
        scanner?.invoke(PairingScanUpdate.Failed(null, "expired"))
        return false
      }
      current?.settleLocked("superseded")
      attempt = Attempt(++generation, invite, label ?: selectedPeer, scanner)
      current = attempt
      scanner?.invoke(PairingScanUpdate.Admitted(attempt.id))
      setState(PairingState(PairingState.WAITING, mac = attempt.label, attempt = attempt.id))
      try {
        val deadline = schedule.schedule(deadlineMs) { onDeadline(attempt) }
        if (attempt.settled) deadline.close() else attempt.deadline = deadline
      } catch (error: RejectedExecutionException) {
        attempt.fail(error)
        return true
      }
    }
    try {
      executor.execute { run(attempt) }
    } catch (error: RejectedExecutionException) {
      attempt.fail(error)
    }
    return true
  }

  /**
   * The person's Codes Match for exactly [attemptId]. The decision is
   * installed before this returns true; the socket write is off-thread.
   */
  fun accept(attemptId: Long): Boolean {
    val line = synchronized(lock) {
      val attempt = current ?: return false
      if (attempt.id != attemptId || attempt.settled || attempt.line == null) return false
      if (attempt.decision != Decision.NONE) return false
      attempt.decision = Decision.ACCEPT
      attempt.line!!
    }
    try {
      answers.execute { line.accept() }
    } catch (_: RejectedExecutionException) {
      cancel(attemptId, "refused")
      return false
    }
    return true
  }

  /** The person's Don't Match for exactly [attemptId], recorded before the ack. */
  fun decline(attemptId: Long): Boolean {
    val line = synchronized(lock) {
      val attempt = current ?: return false
      if (attempt.id != attemptId || attempt.settled || attempt.line == null) return false
      if (attempt.decision == Decision.DECLINE) return false
      attempt.decision = Decision.DECLINE
      attempt.line!!
    }
    try {
      answers.execute { line.decline() }
    } catch (_: RejectedExecutionException) {
      cancel(attemptId, "refused")
      return false
    }
    return true
  }

  /** Cancels [attemptId], or the current attempt when null, with a safe reason. */
  fun cancel(attemptId: Long? = null, reason: String = "cancelled"): Boolean = synchronized(lock) {
    val attempt = current ?: return false
    if (attemptId != null && attempt.id != attemptId) return false
    attempt.settleLocked(reason)
    true
  }

  /** Cancels whatever runs before an engine stop, logout or reset. */
  fun cancelAll(reason: String): Boolean = synchronized(lock) {
    val attempt = current ?: return false
    attempt.settleLocked(reason)
    true
  }

  /** Removes one saved Mac, cancelling an attempt for the same node first. */
  fun forget(peer: String, remove: () -> Boolean): Map<String, Any?> = synchronized(lock) {
    if (current?.invite?.nodeID == peer) current?.settleLocked("forgotten")
    try {
      if (remove()) linkedMapOf("ok" to true) else linkedMapOf("ok" to false, "error" to "storage")
    } catch (_: Exception) {
      linkedMapOf("ok" to false, "error" to "storage")
    }
  }

  /**
   * Cancels any attempt, clears the records and forgets the key. The key is
   * only deleted when the records were cleared: reset is explicit, so it may
   * overwrite an unreadable store, but it never half-resets.
   */
  fun reset(clear: () -> Boolean, forgetKey: () -> Boolean): Map<String, Any?> = synchronized(lock) {
    current?.settleLocked("reset")
    val cleared = try { clear() } catch (_: Exception) { false }
    val keyGone = if (cleared) {
      try { forgetKey() } catch (_: Exception) { false }
    } else {
      false
    }
    if (cleared && keyGone) linkedMapOf("ok" to true)
    else linkedMapOf("ok" to false, "error" to "storage")
  }

  private fun run(attempt: Attempt) {
    synchronized(lock) {
      if (current !== attempt || attempt.settled) return
      attempt.exchangeStarted = true
    }
    try {
      val result = exchange(attempt.invite, attempt::onComparison, attempt::commit, attempt)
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
      attempt.settleLocked("timeout")
    }
  }

  /** Caller holds [lock]. Publishes inside the fence so state and storage agree. */
  private fun setState(next: PairingState) {
    state = next
    publish(next)
  }

  private enum class Decision { NONE, ACCEPT, DECLINE }

  private inner class Attempt(
    val id: Long,
    val invite: NetworkPairInvite,
    val label: String,
    private val scanner: ((PairingScanUpdate) -> Unit)?,
  ) : AttemptIo {
    var line: PairComparison? = null
    var decision = Decision.NONE
    var settled = false
    var exchangeStarted = false
    var deadline: AutoCloseable? = null
    private val deadlineAt = now() + deadlineMs
    private val settledSignal = CompletableFuture<Unit>()
    override val settlement: CompletionStage<Unit> get() = settledSignal
    private var bridge: NetBridge? = null
    private var socket: Socket? = null

    override fun dialTimeoutMs(): Long = (deadlineAt - now()).coerceAtLeast(1)

    override fun attachBridge(next: NetBridge) {
      synchronized(lock) {
        if (settled) {
          next.wipe()
          releaseBridge(next)
          throw AttemptCancelled()
        }
        bridge = next
      }
    }

    override fun attachSocket(next: Socket) {
      synchronized(lock) {
        if (settled) {
          try { next.close() } catch (_: Exception) {}
          throw AttemptCancelled()
        }
        socket = next
      }
    }

    override fun requireActive(): AttemptActive = synchronized(lock) {
      if (settled) throw AttemptCancelled()
      AttemptActive()
    }

    override fun mintIdentity(): DeviceIdentity = synchronized(lock) {
      if (settled) throw AttemptCancelled()
      // Held across creation on purpose: a cancel that won the lock first
      // means no key is minted; one that comes later finds the attempt gone.
      identity()
    }

    fun onComparison(next: PairComparison) {
      synchronized(lock) {
        if (current !== this || settled) {
          next.decline()
          return
        }
        line = next
        scanner?.invoke(PairingScanUpdate.Compare(id, next.code))
        setState(PairingState(PairingState.COMPARING, code = next.code, mac = label, attempt = id))
      }
    }

    /** Runs inside the one-use redemption, after the Mac's proof checked. */
    fun commit(mac: PairedMac) {
      synchronized(lock) {
        if (current !== this || settled) throw AttemptCancelled()
        if (decision == Decision.DECLINE || (scanner != null && decision != Decision.ACCEPT)) {
          settleLocked("declined")
          throw AttemptCancelled()
        }
        if (scanner != null && (mac.nodeID != invite.nodeID || mac.macID != invite.macID ||
            !mac.fingerprint.contentEquals(invite.fingerprint))) {
          settleLocked("identity-mismatch")
          throw AttemptCancelled()
        }
        val shown = line
        if (shown != null && !shown.seal()) {
          settleLocked("declined")
          throw AttemptCancelled()
        }
        try {
          persist(mac)
        } catch (error: Exception) {
          val code = if (error is IllegalStateException && error.message == "identity-mismatch") {
            "identity-mismatch"
          } else {
            "storage"
          }
          settleLocked(code)
          throw error
        }
        settleSuccessLocked(mac)
      }
    }

    fun finish(result: PairResult) {
      synchronized(lock) {
        if (current !== this || settled) return
        val reason = PairingCodes.refusal(result)
        settleLocked(reason, scannerReason = if (reason == "stopped") "refused-stopped" else reason)
      }
    }

    fun fail(error: Throwable) {
      synchronized(lock) {
        if (current !== this || settled) return
        settleLocked(PairingCodes.failure(error))
      }
    }

    /** Caller holds [lock]. One terminal transition, one published reason. */
    fun settleLocked(reason: String, scannerReason: String = reason) {
      if (settled) return
      settled = true
      current = null
      settledSignal.complete(Unit)
      try {
        releaseLocked()
      } finally {
        scanner?.invoke(PairingScanUpdate.Failed(id, scannerReason))
        setState(PairingState(PairingState.FAILED, mac = label, error = reason, attempt = id))
      }
    }

    private fun settleSuccessLocked(mac: PairedMac) {
      settled = true
      current = null
      settledSignal.complete(Unit)
      try {
        releaseLocked()
      } finally {
        scanner?.invoke(PairingScanUpdate.Saved(id, mac))
        setState(PairingState(PairingState.SUCCEEDED, mac = label, attempt = id))
      }
    }

    private fun releaseLocked() {
      if (!exchangeStarted) invite.close()
      deadline?.close()
      deadline = null
      val shown = line
      line = null
      if (shown != null) {
        try { shown.decline() } catch (_: Exception) {}
      }
      socket?.let { held ->
        try { held.close() } catch (_: Exception) {}
      }
      socket = null
      bridge?.let { held ->
        try {
          releaseBridge(held)
        } catch (_: RejectedExecutionException) {
          held.wipe()
        }
      }
      bridge = null
    }
  }

  companion object {
    /**
     * One deadline for the whole attempt: bounded bridge dial, TLS and the
     * Mac's 75 s hold for both comparison votes (Pairing.COMPARE_REPLY_MS).
     */
    const val ATTEMPT_DEADLINE_MS = 120_000L
  }
}
