package expo.modules.appsharemirror

/**
 * The subset of the HEVC sink the dormant grant bridge drives. [MirrorHevcDecoder]
 * implements it; the offline fixture fakes it so no Android codec is needed.
 */
interface MirrorSink {
  fun beginShare(share: Any)
  fun endShare(share: Any): Boolean
  fun submit(share: Any, kind: MirrorWireKind, payload: ByteArray, keyframe: Boolean?): Boolean

  var onFirstFrame: ((MirrorGeometry.Size) -> Unit)?
  var onPictureSizeChanged: ((MirrorGeometry.Size) -> Unit)?
  var onKeyframeRequest: (() -> Unit)?
  var onTerminalError: ((MirrorDecoderError) -> Unit)?
}

/**
 * Dormant bridge between one session picture grant and the HEVC sink. Nothing
 * in the module or the view constructs it: a later adapter owns it, together
 * with the inbound routing and the owned link.
 *
 * [G] is the session's grant type. It is generic so this lane compiles before
 * the W1 grant is folded; the combined integration check instantiates it with
 * the real `PictureGrant`.
 *
 * - The decoder compares share tokens by reference, so the bridge allocates
 *   one stable object per grant epoch and never passes a grant or a boxed id.
 * - Inbound kind 0/1 carries the wire header's actual keyframe flag.
 * - Acceptance is returned only from a rendered callback, with the grant
 *   captured when that share began, never a fresh one, and only while it is
 *   still current. A callback from a replaced share is dropped by token.
 * - Kind 44 is not sent here: [sendKeyframeRequest] is the adapter's owned-link
 *   send, and the bridge calls it only while its grant is still current.
 */
internal class MirrorSinkBridge<G : Any>(
  private val sink: MirrorSink,
  private val currentGrant: () -> G?,
  private val sameGrant: (G, G) -> Boolean = { a, b -> a == b },
  private val accept: (G, Long, MirrorGeometry.Size) -> Unit,
  private val sendKeyframeRequest: (G) -> Unit = {},
  private val onTerminalError: (MirrorDecoderError) -> Unit = {},
) {
  private val lock = Any()
  private var grant: G? = null
  private var share: Any? = null
  private var sequence = 0L
  private var closed = false

  init {
    sink.onKeyframeRequest = {
      val captured = synchronized(lock) { grant }
      if (captured != null && isCurrent(captured)) sendKeyframeRequest(captured)
    }
    sink.onTerminalError = { error -> onTerminalError(error) }
  }

  /**
   * Binds the decoder share to [next], the grant the session currently owns.
   * An equal grant keeps the same share object; a different one ends the old
   * share and starts a new epoch with a new token and sequence. Callbacks are
   * bound before the share starts.
   */
  fun onGrant(next: G?): Boolean = synchronized(lock) {
    if (closed) return false
    val current = grant
    if (next == null) {
      share?.let { sink.endShare(it) }
      share = null
      grant = null
      sequence = 0
      unbindRendered()
      return true
    }
    if (current != null && sameGrant(current, next)) {
      // Same picture epoch: keep the token the decoder already knows.
      grant = next
      return true
    }
    share?.let { sink.endShare(it) }
    val token = Any()
    share = token
    grant = next
    sequence = 0
    bindRendered(token)
    sink.beginShare(token)
    true
  }

  /**
   * One inbound kind 0/1 with the header's keyframe flag. False when no grant
   * share is bound or the kind is not media.
   */
  fun inbound(kind: MirrorWireKind, payload: ByteArray, isKeyframe: Boolean): Boolean {
    if (kind != MirrorWireKind.PARAMETER_SETS && kind != MirrorWireKind.FRAME) return false
    val token = synchronized(lock) { share } ?: return false
    return sink.submit(token, kind, payload, isKeyframe)
  }

  /** Ends the share and unbinds every callback this bridge installed. */
  fun close() {
    synchronized(lock) {
      if (closed) return
      closed = true
      share?.let { sink.endShare(it) }
      share = null
      grant = null
    }
    sink.onFirstFrame = null
    sink.onPictureSizeChanged = null
    sink.onKeyframeRequest = null
    sink.onTerminalError = null
  }

  private fun bindRendered(token: Any) {
    sink.onFirstFrame = { size -> rendered(token, size) }
    sink.onPictureSizeChanged = { size -> rendered(token, size) }
  }

  private fun unbindRendered() {
    sink.onFirstFrame = null
    sink.onPictureSizeChanged = null
  }

  private fun isCurrent(captured: G): Boolean =
    currentGrant()?.let { sameGrant(it, captured) } == true

  /**
   * The only acceptance path: a rendered callback whose share token is still
   * the current one. The original grant is returned, never a fresh read, and
   * the sequence is monotonic inside the share.
   */
  private fun rendered(token: Any, size: MirrorGeometry.Size) {
    if (!size.width.isFinite() || !size.height.isFinite() ||
      size.width <= 0 || size.height <= 0
    ) {
      return
    }
    val captured = synchronized(lock) {
      if (closed || share !== token) return
      grant ?: return
    }
    if (!isCurrent(captured)) return
    val accepted = synchronized(lock) {
      if (closed || share !== token) return
      val live = grant ?: return
      if (!sameGrant(live, captured)) return
      sequence += 1
      sequence
    }
    accept(captured, accepted, size)
  }
}
