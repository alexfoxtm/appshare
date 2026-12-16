package expo.modules.appsharemirror

internal interface MirrorSink {
  val attachmentLedger: MirrorAttachmentLedger
  fun shutdown(onReleased: ((Boolean) -> Unit)?): Boolean

  fun beginShare(share: Any)
  fun endShare(share: Any): Boolean
  fun submit(share: Any, kind: MirrorWireKind, payload: ByteArray, keyframe: Boolean?): Boolean

  var onRendered: MirrorRenderObserver?
  var onKeyframeRequest: (() -> Unit)?
  var onTerminalError: ((MirrorDecoderError) -> Unit)?
}

/** The decoder supplies a fence for the codec that rendered the accepted pixel. */
internal class MirrorRendered(
  val share: Any,
  val attachment: Any,
  val size: MirrorGeometry.Size,
  val ingressGeneration: Long,
  val isCurrent: () -> Boolean,
)

internal class MirrorRenderObserver(
  // The observer reads the published snapshot without taking the bridge or session lock.
  val ingressGeneration: () -> Long,
  val deliver: (MirrorRendered) -> Unit,
)

/** Per-codec suppression of repeated sizes while render admission is uninterrupted. */
internal class MirrorRenderReports {
  private var size: MirrorGeometry.Size? = null
  private var generation = Long.MIN_VALUE

  val isFirst get() = size == null

  fun record(renderedSize: MirrorGeometry.Size, ingressGeneration: Long): Boolean {
    if (size == renderedSize && generation == ingressGeneration) return false
    size = renderedSize
    generation = ingressGeneration
    return true
  }
}

/** Translates the exact traveling grant into the decoder's reference identity. */
internal class MirrorSinkBridge<G : Any>(
  private val sink: MirrorSink,
  private val currentGrant: () -> G?,
  renderGeneration: () -> Long = { 0 },
  private val accept: (G, MirrorRendered, Long) -> Unit,
  private val sendKeyframeRequest: (G) -> Unit = {},
  private val onTerminalError: (G) -> Unit = {},
) {
  private val lock = Any()
  private var grant: G? = null
  private var share: Any? = null
  private var renderSequence = 0L
  private var closed = false

  private val renderRecipient = MirrorRenderObserver(renderGeneration, ::rendered)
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
  ): Boolean {
    if (kind != MirrorWireKind.PARAMETER_SETS && kind != MirrorWireKind.FRAME) return false
    return synchronized(lock) {
      if (closed || this.grant != grant || currentGrant() != grant) return false
      val identity = share ?: return false
      submitIfCurrent { sink.submit(identity, kind, payload, isKeyframe) }
    }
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
      bound to ++renderSequence
    }
    accept(captured, render, sequence)
  }
}
