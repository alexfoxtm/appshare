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
import java.util.concurrent.RejectedExecutionException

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

  /** Admits this attempt to the saved Macs, once, and returns the device key it must use. */
  fun mintIdentity(): DeviceIdentity

  /** The Mac answered that it paired, before anything about that answer was checked. */
  fun macGranted()

  /**
   * Reads the Mac's answer (and records the trust it carries) as one step: an end that lands
   * meanwhile is reported by the answer's own outcome, never as a plain failure first.
   */
  fun answer(read: () -> PairResult): PairResult
}

/** Marker: [AttemptIo.requireActive] returned, so the caller still owns the attempt. */
class AttemptActive internal constructor()

/**
 * The single active pairing attempt.
 *
 * [lock] guards which attempt is current and what it published. It is never held while a key is
 * made, the saved Macs are read or written, or a socket is closed. What ends an attempt is its
 * [AttemptGate]: the gate is checked before the key is made, before the proof and Codes Match
 * leave the phone, and by the store as the last step before its write. A cancel that loses to
 * that last check changes nothing, and the save reports its own result.
 *
 * Every published state carries its attempt id, and every answer carries one back, so a tap on an
 * old card cannot accept, decline or cancel a newer attempt.
 */
class PairingCoordinator(
  private val executor: Executor,
  private val exchange: (NetworkPairInvite, (PairComparison) -> Unit, (PairedMac) -> Unit, AttemptIo) -> PairResult,
  private val home: () -> NetworkPairingHome?,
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

  /** The saved Macs share this phone's key, so this coordinator must not delete it. */
  internal val savesToHome: Boolean get() = home() != null

  fun snapshot(): PairingState = synchronized(lock) { state }

  /**
   * Starts one attempt from a natively scanned invite after the person chose
   * [selectedPeer] and consented. An expired invite or a different node is
   * refused without changing the current attempt or its visible state.
   */
  fun start(invite: NetworkPairInvite, selectedPeer: String, label: String?): Boolean =
    start(invite, selectedPeer, label, AttemptGate(), scanner = null)

  internal fun startScanner(
    invite: NetworkPairInvite,
    gate: AttemptGate,
    scanner: (PairingScanUpdate) -> Unit,
  ) {
    start(invite, invite.nodeID, null, gate, scanner)
  }

  private fun start(
    invite: NetworkPairInvite,
    selectedPeer: String,
    label: String?,
    gate: AttemptGate,
    scanner: ((PairingScanUpdate) -> Unit)?,
  ): Boolean {
    fun refuse(reason: String): Boolean {
      invite.close()
      scanner?.invoke(PairingScanUpdate.Failed(null, reason))
      return false
    }
    if (invite.isExpired(now()) || invite.nodeID != selectedPeer) return refuse("expired")
    synchronized(lock) { current }?.end("superseded")
    val attempt = Attempt(invite, label ?: selectedPeer, gate, scanner)
    val admitted = synchronized(lock) {
      // A save that already won, or another thread's attempt, keeps its place.
      if (current != null) return@synchronized false
      attempt.id = ++generation
      current = attempt
      scanner?.invoke(PairingScanUpdate.Admitted(attempt.id))
      setState(PairingState(PairingState.WAITING, mac = attempt.label, attempt = attempt.id))
      true
    }
    if (!admitted) return refuse("busy")
    try {
      attempt.holdDeadline(schedule.schedule(deadlineMs) { attempt.end("timeout") })
      // A cancel may have closed the gate before this attempt was there to be ended.
      gate.reason?.let(attempt::end)
      executor.execute { run(attempt) }
    } catch (error: RejectedExecutionException) {
      attempt.fail(error)
    }
    return true
  }

  /**
   * The person's Codes Match for exactly [attemptId]. The socket write is off-thread, and the
   * gate is asked once more immediately before it.
   */
  fun accept(attemptId: Long): Boolean {
    val attempt = synchronized(lock) {
      val attempt = current ?: return false
      if (attempt.id != attemptId || attempt.settled || attempt.accepted || attempt.line == null) return false
      attempt.accepted = true
      attempt
    }
    try {
      answers.execute { attempt.sendAccept() }
    } catch (_: RejectedExecutionException) {
      attempt.end("refused")
      return false
    }
    return true
  }

  /** The person's Don't Match for exactly [attemptId]. */
  fun decline(attemptId: Long): Boolean = cancel(attemptId, "declined")

  /**
   * Cancels [attemptId], or the current attempt when null, with a safe reason. False when there
   * is nothing to cancel or its save already won.
   */
  fun cancel(attemptId: Long? = null, reason: String = "cancelled"): Boolean {
    val attempt = synchronized(lock) { current } ?: return false
    if (attemptId != null && attempt.id != attemptId) return false
    return attempt.end(reason)
  }

  /** Cancels whatever runs before an engine stop, logout or reset. */
  fun cancelAll(reason: String): Boolean = cancel(null, reason)

  /** Removes one Mac from the old store, cancelling an attempt for the same node first. */
  fun forget(peer: String, remove: () -> Boolean): Map<String, Any?> {
    synchronized(lock) { current?.takeIf { it.invite.nodeID == peer } }?.end("forgotten")
    return try {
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
  fun reset(clear: () -> Boolean, forgetKey: () -> Boolean): Map<String, Any?> {
    cancelAll("reset")
    val cleared = try { clear() } catch (_: Exception) { false }
    val keyGone = if (cleared) {
      try { forgetKey() } catch (_: Exception) { false }
    } else {
      false
    }
    return if (cleared && keyGone) linkedMapOf("ok" to true)
    else linkedMapOf("ok" to false, "error" to "storage")
  }

  private fun run(attempt: Attempt) {
    if (!attempt.begin()) return
    try {
      val invite = attempt.invite
      // Before the network: a Mac that is already saved is refused even when it is offline.
      requireHome().check(invite.macID, invite.fingerprint, invite.nodeID)
      attempt.finish(exchange(invite, attempt::onComparison, attempt::commit, attempt))
    } catch (error: Throwable) {
      attempt.fail(error)
    } finally {
      attempt.invite.close()
    }
  }

  private fun requireHome() = home() ?: throw PairingRefused(PairingRefused.UNAVAILABLE)

  /** Caller holds [lock]. Publishes inside the fence so state and outcome agree. */
  private fun setState(next: PairingState) {
    state = next
    publish(next)
  }

  private inner class Attempt(
    val invite: NetworkPairInvite,
    val label: String,
    private val gate: AttemptGate,
    private val scanner: ((PairingScanUpdate) -> Unit)?,
  ) : AttemptIo {
    var id = 0L
    var line: PairComparison? = null
    var accepted = false
    var settled = false
    private var exchangeStarted = false
    private var deadline: AutoCloseable? = null
    private val deadlineAt = now() + deadlineMs
    private val settledSignal = CompletableFuture<Unit>()
    override val settlement: CompletionStage<Unit> get() = settledSignal
    private var bridge: NetBridge? = null
    private var socket: Socket? = null
    private var admission: NetworkPairingHome.Admission? = null

    fun holdDeadline(next: AutoCloseable) {
      val late = synchronized(lock) {
        if (!settled) deadline = next
        settled
      }
      if (late) next.close()
    }

    fun begin(): Boolean = synchronized(lock) {
      if (current !== this || settled) return false
      exchangeStarted = true
      true
    }

    override fun dialTimeoutMs(): Long = (deadlineAt - now()).coerceAtLeast(1)

    override fun attachBridge(next: NetBridge) {
      val held = synchronized(lock) {
        if (active()) bridge = next
        bridge === next
      }
      if (!held) {
        next.wipe()
        releaseBridge(next)
        throw AttemptCancelled()
      }
    }

    override fun attachSocket(next: Socket) {
      val held = synchronized(lock) {
        if (active()) socket = next
        socket === next
      }
      if (!held) {
        try { next.close() } catch (_: Exception) {}
        throw AttemptCancelled()
      }
    }

    override fun requireActive(): AttemptActive {
      if (!synchronized(lock) { active() }) throw AttemptCancelled()
      return AttemptActive()
    }

    /** Caller holds [lock]. */
    private fun active() = !settled && gate.isOpen

    override fun mintIdentity(): DeviceIdentity {
      requireActive()
      val admitted = requireHome().admit(invite.macID, invite.fingerprint, invite.nodeID, gate)
      synchronized(lock) {
        if (!active()) throw AttemptCancelled()
        check(admission == null) { "an attempt is admitted once" }
        admission = admitted
      }
      return admitted.identity
    }

    override fun macGranted() = gate.macGranted()

    override fun answer(read: () -> PairResult): PairResult {
      gate.answerStarted()
      try {
        return read()
      } finally {
        gate.answerFinished()
      }
    }

    fun onComparison(next: PairComparison) {
      val shown = synchronized(lock) {
        if (current !== this || !active()) return@synchronized false
        line = next
        scanner?.invoke(PairingScanUpdate.Compare(id, next.code))
        setState(PairingState(PairingState.COMPARING, code = next.code, mac = label, attempt = id))
        true
      }
      if (!shown) next.decline()
    }

    fun sendAccept() {
      val shown = synchronized(lock) { line } ?: return
      if (gate.affirm()) shown.accept()
    }

    /** Runs inside the one-use redemption, after the Mac's proof checked. */
    fun commit(mac: PairedMac) {
      val (admitted, shown) = synchronized(lock) {
        if (current !== this || settled) throw AttemptCancelled()
        admission to line
      }
      val recognition = mac.recognitionKey
      // The peer is not compared: the invite's node is stamped on the record by the exchange,
      // and the connection verifies the Mac's key, not its routing id. macID and fingerprint
      // below are the values TLS proved.
      if (admitted == null || shown == null || recognition == null ||
        mac.macID != invite.macID || !mac.fingerprint.contentEquals(invite.fingerprint)) {
        end("identity-mismatch")
        throw AttemptCancelled()
      }
      if (!shown.seal()) {
        end("declined")
        throw AttemptCancelled()
      }
      try {
        admitted.save(mac.name, recognition)
      } catch (error: Exception) {
        gate.revoke("storage")
        conclude(failed(gate.reason ?: "storage", refusedByMac = false))
        throw error
      }
      conclude(PairingScanUpdate.Saved(id, mac))
    }

    fun finish(result: PairResult) {
      val reason = PairingCodes.refusal(result)
      end(if (reason == "stopped") "refused-stopped" else reason, refusedByMac = !result.ok)
    }

    fun fail(error: Throwable) {
      end(PairingCodes.failure(error))
    }

    /** Closes the gate, then reports why. False when the save already won and will report itself. */
    fun end(reason: String, refusedByMac: Boolean = false): Boolean {
      if (!gate.revoke(reason)) return false
      // A cancel that lands while the Mac's answer is read must not report first: the answer
      // may still carry the Mac's trust. Its own thread concludes once it is done.
      val release = synchronized(lock) { if (gate.answerPending) takeResources() else null }
      if (release != null) {
        release()
        return true
      }
      conclude(failed(gate.reason ?: reason, refusedByMac))
      return true
    }

    /** A Mac that may have trusted this phone is never reported as a plain failure. */
    private fun failed(reason: String, refusedByMac: Boolean) = PairingScanUpdate.Failed(
      id, if (gate.macMayTrust && !refusedByMac) "unconfirmed" else reason,
    )

    /** One terminal transition, one published result. The attempt stays current until released. */
    private fun conclude(result: PairingScanUpdate) {
      val release = synchronized(lock) {
        if (settled) return
        settled = true
        takeResources()
      }
      settledSignal.complete(Unit)
      try {
        release()
      } finally {
        synchronized(lock) {
          current = null
          scanner?.invoke(result)
          setState(
            if (result is PairingScanUpdate.Failed) {
              PairingState(PairingState.FAILED, mac = label, error = result.reason, attempt = id)
            } else {
              PairingState(PairingState.SUCCEEDED, mac = label, attempt = id)
            },
          )
        }
      }
    }

    /** Caller holds [lock]; the returned work closes sockets and must run without it. */
    private fun takeResources(): () -> Unit {
      val unused = invite.takeIf { !exchangeStarted }
      val timer = deadline
      val shown = line
      val raw = socket
      val held = bridge
      deadline = null
      line = null
      socket = null
      bridge = null
      return {
        unused?.close()
        timer?.close()
        try { shown?.decline() } catch (_: Exception) {}
        try { raw?.close() } catch (_: Exception) {}
        if (held != null) {
          try {
            releaseBridge(held)
          } catch (_: RejectedExecutionException) {
            held.wipe()
          }
        }
      }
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
