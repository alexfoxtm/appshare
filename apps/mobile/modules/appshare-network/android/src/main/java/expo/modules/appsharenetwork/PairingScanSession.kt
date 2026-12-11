package expo.modules.appsharenetwork

import sill.protocol.PairedMac

/**
 * Opens one revocable native owner, including before camera consent. Stop and logout retire
 * that owner. Lease calls enqueue work and report operation failures through the update sink.
 */
internal fun interface PairingScanProvider {
  fun open(peer: String?, onUpdate: (PairingScanUpdate) -> Unit): PairingScanAttempt
}

internal interface PairingScanAttempt {
  fun identifyPeer(peer: String): Boolean

  /** Takes ownership of the invite. Deliver Admitted before any update for that attempt. */
  fun start(invite: NetworkPairInvite)
  fun answer(attempt: Long, matches: Boolean)

  /** Retires this owner even during admission, then delivers its authoritative terminal update. */
  fun cancel()
}

internal sealed interface PairingScanUpdate {
  data class Admitted(val attempt: Long) : PairingScanUpdate
  data class Compare(val attempt: Long, val digits: String) : PairingScanUpdate
  /** Emitted only from the verified save for this attempt, using its exact persisted record. */
  data class Saved(val attempt: Long, val record: PairedMac) : PairingScanUpdate
  data class Failed(val attempt: Long?, val reason: String) : PairingScanUpdate
}

internal sealed interface PairingScanPrompt {
  data class Scan(val issue: String? = null) : PairingScanPrompt
  data class Consent(val macId: String) : PairingScanPrompt
  data object Waiting : PairingScanPrompt
  data class Compare(val attempt: Long, val digits: String) : PairingScanPrompt
}

internal interface PairingScanCamera {
  fun start(onFrame: (PairingScanFrame) -> Unit, onFailure: () -> Unit)
  fun stop()
}

internal sealed interface PairingScanFrame {
  data class Invite(val value: NetworkPairInvite) : PairingScanFrame
  data object Invalid : PairingScanFrame
}

/** Presentation state and camera deliveries are confined to the main queue. */
internal class PairingScanSession(
  private val options: PairingScanOptions,
  private val ownsPresentation: () -> Boolean,
  private val dispatch: (() -> Unit) -> Unit,
  private val dismiss: () -> Unit,
  private val resolve: (String) -> Unit,
) {
  private var lease: PairingScanAttempt? = null
  private var camera: PairingScanCamera? = null
  private var render: ((PairingScanPrompt) -> Unit)? = null
  private var prompt: PairingScanPrompt = PairingScanPrompt.Scan()
  private var invite: NetworkPairInvite? = null
  private var requestedPeer: String? = null
  private var requestedPin: ByteArray? = null
  private var attempt: Long? = null
  private var matchesAnswer: Boolean? = null
  private var closing = false
  private var finished = false

  fun open(provider: PairingScanProvider) {
    try {
      lease = provider.open(options.selectedPeer) { update -> dispatch { onUpdate(update) } }
    } catch (error: Exception) {
      finish(PairingScanPolicy.failure(PairingScanPolicy.safeFailure(PairingCodes.failure(error))))
    }
  }

  fun attach(camera: PairingScanCamera, render: (PairingScanPrompt) -> Unit) {
    this.camera = camera
    this.render = render
    render(prompt)
  }

  fun startCamera() {
    if (!canInteract() || prompt !is PairingScanPrompt.Scan) return
    camera?.start(::onFrame) { close("pairing-unavailable") }
  }

  fun pauseCamera() {
    camera?.stop()
  }

  private fun onFrame(frame: PairingScanFrame) {
    if (!canInteract() || prompt !is PairingScanPrompt.Scan) {
      if (frame is PairingScanFrame.Invite) frame.value.close()
      return
    }
    when (frame) {
      PairingScanFrame.Invalid -> show(PairingScanPrompt.Scan("invalid-code"))
      is PairingScanFrame.Invite -> {
        val scanned = frame.value
        if (options.selectedPeer != null && scanned.nodeID != options.selectedPeer) {
          scanned.close()
          show(PairingScanPrompt.Scan("wrong-mac"))
          return
        }
        if (lease?.identifyPeer(scanned.nodeID) != true) {
          scanned.close()
          return
        }
        pauseCamera()
        invite = scanned
        show(PairingScanPrompt.Consent(scanned.macID))
      }
    }
  }

  fun consent() {
    if (!canInteract()) return
    val scanned = invite ?: return
    val owner = lease ?: return close("pairing-unavailable")
    invite = null
    if (scanned.isExpired(System.currentTimeMillis())) {
      scanned.close()
      return close("refused-expired")
    }
    requestedPeer = scanned.nodeID
    requestedPin = scanned.fingerprint.copyOf()
    show(PairingScanPrompt.Waiting)
    owner.start(scanned)
  }

  fun answer(id: Long, matches: Boolean) {
    if (!canInteract() || (prompt as? PairingScanPrompt.Compare)?.attempt != id || attempt != id) return
    matchesAnswer = matches
    show(PairingScanPrompt.Waiting)
    lease?.answer(id, matches)
  }

  private fun onUpdate(update: PairingScanUpdate) {
    if (finished) return
    if (!closing && !ownsPresentation()) close()
    if (finished) return
    when (update) {
      is PairingScanUpdate.Admitted -> {
        if (requestedPeer != null && attempt == null && update.attempt > 0) attempt = update.attempt
      }
      is PairingScanUpdate.Compare -> {
        if (!closing && attempt == update.attempt && matchesAnswer == null && prompt == PairingScanPrompt.Waiting) {
          if (!DIGITS.matches(update.digits)) close("refused")
          else show(PairingScanPrompt.Compare(update.attempt, update.digits))
        }
      }
      is PairingScanUpdate.Saved -> {
        val peer = requestedPeer
        val pin = requestedPin
        if (attempt == update.attempt && peer != null && pin != null) {
          val result = if (matchesAnswer == true) PairingScanPolicy.saved(update.record, peer, pin)
          else PairingScanPolicy.failure("not-paired")
          finish(result)
        }
      }
      is PairingScanUpdate.Failed -> if (attempt == update.attempt) {
        finish(PairingScanPolicy.failure(PairingScanPolicy.safeFailure(update.reason)))
      }
    }
  }

  fun close(reason: String = "cancelled") {
    if (closing || finished) return
    closing = true
    releasePresentation()
    // After start, wait for the provider's terminal result. A save that
    // already won its fence must still complete the original request.
    val owner = lease
    owner?.cancel()
    if (requestedPeer == null || owner == null) finish(PairingScanPolicy.failure(reason))
  }

  private fun canInteract(): Boolean {
    if (closing || finished) return false
    if (ownsPresentation()) return true
    close()
    return false
  }

  private fun show(next: PairingScanPrompt) {
    if (prompt == next) return
    prompt = next
    render?.invoke(next)
  }

  private fun releasePresentation() {
    pauseCamera()
    camera = null
    render = null
    invite?.close()
    invite = null
    prompt = PairingScanPrompt.Waiting
    dismiss()
  }

  private fun finish(reply: String) {
    if (finished) return
    finished = true
    if (!closing) releasePresentation()
    lease = null
    requestedPin = null
    resolve(reply)
  }

  private companion object {
    val DIGITS = Regex("[0-9]{6}")
  }
}
