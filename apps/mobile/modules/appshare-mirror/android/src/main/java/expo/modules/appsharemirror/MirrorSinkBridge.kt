package expo.modules.appsharemirror

/** Values frozen when a picture packet entered the receive loop, carried to codec admission. */
internal data class MirrorAdmission(
  /** The picture-access generation at packet ingress; a later one never relabels it. */
  val ingressGeneration: Long = 0,
  /** The input revision at packet ingress; a grant approved later never relabels it. */
  val controlRevision: Long = 0,
)

internal interface MirrorSink {
  val attachmentLedger: MirrorAttachmentLedger
  fun shutdown(onReleased: ((Boolean) -> Unit)?): Boolean

  fun beginShare(share: Any)
  fun endShare(share: Any): Boolean
  fun awaitDeltaRoom(share: Any, bytes: Int) {}
  fun submit(share: Any, kind: MirrorWireKind, payload: ByteArray, keyframe: Boolean?): Boolean
  /** Carries the packet's frozen admission; sinks without revisions keep the plain form. */
  fun submit(
    share: Any, kind: MirrorWireKind, payload: ByteArray, keyframe: Boolean?, admission: MirrorAdmission,
  ): Boolean = submit(share, kind, payload, keyframe)

  var onRendered: MirrorRenderObserver?
  var onKeyframeRequest: (() -> Unit)?
  var onTerminalError: ((MirrorDecoderError) -> Unit)?
}

/**
 * Optional sink capability: the decoder lost its reference chain or replaced
 * its configuration and the picture is frozen. The argument is the readiness
 * generation that was displaced: a decision made under it is stale even when
 * the codec that produced it is already gone, and a newer decision is not.
 */
internal interface MirrorSyncLossSink {
  var onSyncLoss: ((Long) -> Unit)?
}

/**
 * Optional sink capability: the decoder is waiting for its own keyframe after
 * a reference loss. The slow-link rule stays silent while it is true: the
 * link is not what froze the picture.
 */
internal interface MirrorRecoverySink {
  val isRecovering: Boolean
}

/**
 * Optional sink capability: one exact generation for the decoder and Surface
 * attachment readiness. It moves synchronously under the decoder lock on a
 * reference-chain loss, a terminal failure and any codec or attachment
 * reconfiguration, so a consumer can invalidate a frozen picture before any
 * posted cleanup runs.
 */
internal interface MirrorReadinessSink {
  val readinessGeneration: Long

  /** First readiness after the last reference loss, share change or attachment change. */
  val uninterruptedSince: Long get() = readinessGeneration

  /** Forces the next rendered frame to be reported even at an unchanged size. */
  fun requestRenderReport() {}
}

/** The decoder supplies a fence for the codec that rendered the accepted pixel. */
internal class MirrorRendered(
  val share: Any,
  val attachment: Any,
  val size: MirrorGeometry.Size,
  val ingressGeneration: Long,
  /** Input revision stamped when this exact unit was admitted to the codec. */
  val controlRevision: Long = 0,
  /** The decoder/attachment readiness this pixel was produced under. */
  val readinessGeneration: Long = 0,
  val isCurrent: () -> Boolean,
)

internal class MirrorRenderObserver(
  // The observer reads the published snapshot without taking the bridge or session lock.
  val ingressGeneration: () -> Long,
  val controlRevision: () -> Long,
  val deliver: (MirrorRendered) -> Unit,
)

/** Per-codec suppression of repeated sizes while render admission is uninterrupted. */
internal class MirrorRenderReports {
  private var size: MirrorGeometry.Size? = null
  private var generation = Long.MIN_VALUE
  private var control = Long.MIN_VALUE
  private var readiness = Long.MIN_VALUE

  val isFirst get() = size == null

  /**
   * Drops the suppression identity so the next render is reported even when
   * nothing about the stream changed: a view that lost and regained its shown
   * frame needs one fresh confirmation on the same picture.
   */
  fun invalidate() {
    size = null
    generation = Long.MIN_VALUE
    control = Long.MIN_VALUE
    readiness = Long.MIN_VALUE
  }

  fun record(
    renderedSize: MirrorGeometry.Size,
    ingressGeneration: Long,
    controlRevision: Long = 0,
    readinessGeneration: Long = 0,
  ): Boolean {
    if (size == renderedSize && generation == ingressGeneration && control == controlRevision &&
      readiness == readinessGeneration
    ) return false
    size = renderedSize
    generation = ingressGeneration
    control = controlRevision
    readiness = readinessGeneration
    return true
  }
}

/** Translates the exact traveling grant into the decoder's reference identity. */
internal class MirrorSinkBridge<G : Any>(
  private val sink: MirrorSink,
  private val currentGrant: () -> G?,
  renderGeneration: () -> Long = { 0 },
  controlRevision: () -> Long = { 0 },
  private val readiness: () -> Long = { 0 },
  private val accept: (G, MirrorRendered, Long) -> Unit,
  private val sendKeyframeRequest: (G) -> Unit = {},
  private val onTerminalError: (G) -> Unit = {},
) {
  private val lock = Any()
  private var grant: G? = null
  private var share: Any? = null
  private var renderSequence = 0L
  private var closed = false

  private val renderRecipient = MirrorRenderObserver(renderGeneration, controlRevision, ::rendered)
  private val keyframeRecipient: () -> Unit = {
    currentBoundGrant()?.let(sendKeyframeRequest)
  }
  private val terminalRecipient: (MirrorDecoderError) -> Unit = {
    currentBoundGrant()?.let(onTerminalError)
  }

  init {
    sink.onRendered = renderRecipient
    sink.onKeyframeRequest = keyframeRecipient
    sink.onTerminalError = terminalRecipient
  }

  // Reconcile under the same lock that admits media. Keep the decoder on a
  // still displayed grant during a pending switch, where media admission pauses.
  fun reconcile(desiredGrant: () -> G?) = synchronized(lock) {
    if (closed) return
    val next = desiredGrant()
    if (grant == next) return
    share?.let { sink.endShare(it) }
    grant = next
    share = next?.let { Any().also(sink::beginShare) }
  }

  fun isBound(grant: G): Boolean = synchronized(lock) { !closed && this.grant == grant }

  fun inbound(
    grant: G, kind: MirrorWireKind, payload: ByteArray, isKeyframe: Boolean,
    submitIfCurrent: (() -> Boolean) -> Boolean = { it() },
    admission: MirrorAdmission = MirrorAdmission(),
  ): Boolean {
    if (kind != MirrorWireKind.PARAMETER_SETS && kind != MirrorWireKind.FRAME) return false
    // This monitor orders share ownership and the render sequence; it is not
    // the media fence. A submit can run for one whole Annex B conversion, and
    // a main-thread readiness callback must not wait behind it. Capture the
    // identity here, then submit outside: the sink's share token rejects a
    // packet that a reconcile retired midway, exactly as it did when the
    // submit held this lock.
    val identity = synchronized(lock) {
      if (closed || this.grant != grant || currentGrant() != grant) return false
      share ?: return false
    }
    // Only the serial reader may wait. Recheck ingress, foreground and deadline
    // after the wait, without holding any of their revocation locks across it.
    if (kind == MirrorWireKind.FRAME && !isKeyframe) sink.awaitDeltaRoom(identity, payload.size)
    return submitIfCurrent { sink.submit(identity, kind, payload, isKeyframe, admission) }
  }

  fun close() = synchronized(lock) {
    if (closed) return
    closed = true
    share?.let { sink.endShare(it) }
    share = null
    grant = null
    if (sink.onRendered === renderRecipient) sink.onRendered = null
    if (sink.onKeyframeRequest === keyframeRecipient) sink.onKeyframeRequest = null
    if (sink.onTerminalError === terminalRecipient) sink.onTerminalError = null
  }

  private fun currentBoundGrant(): G? = synchronized(lock) {
    grant?.takeIf { !closed && currentGrant() == it }
  }

  private fun rendered(render: MirrorRendered) {
    val (captured, sequence) = synchronized(lock) {
      if (closed || share !== render.share) return
      val bound = grant ?: return
      if (currentGrant() != bound || render.ingressGeneration != renderRecipient.ingressGeneration()) return
      // A pixel produced before a loss or reconfiguration may not settle the new one.
      if (render.readinessGeneration != readiness()) return
      bound to ++renderSequence
    }
    accept(captured, render, sequence)
  }
}
