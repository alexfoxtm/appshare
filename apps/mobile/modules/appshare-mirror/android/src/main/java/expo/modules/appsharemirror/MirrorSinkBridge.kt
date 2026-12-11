package expo.modules.appsharemirror

/**
 * The subset of the HEVC sink the dormant grant bridge drives. [MirrorHevcDecoder]
 * implements it; the offline fixture fakes it so no Android codec is needed.
 */
internal interface MirrorSink {
  fun beginShare(share: Any)
  fun endShare(share: Any): Boolean
  fun submit(share: Any, kind: MirrorWireKind, payload: ByteArray, keyframe: Boolean?): Boolean

  var onFirstFrame: ((MirrorGeometry.Size) -> Unit)?
  var onPictureSizeChanged: ((MirrorGeometry.Size) -> Unit)?
  var onKeyframeRequest: (() -> Unit)?
  var onTerminalError: ((MirrorDecoderError) -> Unit)?
}

/**
 * One immutable share identity. The decoder compares share tokens by
 * reference, so this object, never a grant or a boxed id, is what it sees.
 * The sequence lets a consumer order identities without reading mutable state.
 */
internal class MirrorShareIdentity(val sequence: Long) {
  override fun toString(): String = "MirrorShareIdentity($sequence)"
}

/**
 * One genuine render, scoped to the share identity and the grant captured when
 * that share began. [sequence] is monotonic for the bridge's lifetime, so it
 * survives a grant rotation (the session's picture sequence is per
 * connection, not per share).
 */
internal data class MirrorRender<G : Any>(
  val share: MirrorShareIdentity,
  val grant: G,
  val sequence: Long,
  val size: MirrorGeometry.Size,
)

/**
 * Dormant bridge between one session picture grant and the HEVC sink. Nothing
 * in the module or the view constructs it: a later adapter owns it, together
 * with the inbound routing and the owned link.
 *
 * [G] is the session's grant type. It is generic so this lane compiles before
 * the W1 grant is folded; the combined integration check instantiates it with
 * the real `PictureGrant`.
 *
 * Consumer obligations, where production binding is still unowned:
 * - `currentGrant` must be a synchronous snapshot of the session's authoritative
 *   grant for this connection, taken under the session's own fence. The W1
 *   methods are suspend and mutex-guarded; the adapter must supply the snapshot
 *   or drive this bridge from a coroutine on the session's dispatcher.
 * - `accept` is the session's `surfaceAccepted(grant, sequence, size)`. It must
 *   be called with this bridge's captured grant, never a fresh read.
 * - `sendKeyframeRequest` must launch on an IO scope and call the owning
 *   `MirrorLink.send(KEYFRAME_REQUEST, null) { session.pictureGrant(owner) == grant }`.
 *   It must not block the main thread.
 * - `onRender` is a display notification only; it never replaces `accept`.
 */
internal class MirrorSinkBridge<G : Any>(
  private val sink: MirrorSink,
  private val currentGrant: () -> G?,
  private val sameGrant: (G, G) -> Boolean = { a, b -> a == b },
  private val accept: (G, Long, MirrorGeometry.Size) -> Unit,
  private val sendKeyframeRequest: (G) -> Unit = {},
  private val onTerminalError: (MirrorDecoderError) -> Unit = {},
  private val onRender: (MirrorRender<G>) -> Unit = {},
) {
  private val lock = Any()
  private var grant: G? = null
  private var share: MirrorShareIdentity? = null
  private var shareSequence = 0L
  private var renderSequence = 0L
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
   * An equal grant keeps the same share identity; a grant that is no longer
   * current is ignored, so a delayed callback cannot displace or revive a
   * newer share. Callbacks are bound before the share starts.
   */
  fun onGrant(next: G?): Boolean = synchronized(lock) {
    if (closed) return false
    if (next == null) {
      share?.let { sink.endShare(it) }
      share = null
      grant = null
      unbindRendered()
      return true
    }
    // The session is the authority: never bind a grant it has already moved.
    if (currentGrant()?.let { sameGrant(it, next) } != true) return false
    val bound = grant
    if (bound != null && sameGrant(bound, next)) {
      // Same picture epoch: keep the identity and the original grant instance.
      return true
    }
    share?.let { sink.endShare(it) }
    val identity = MirrorShareIdentity(++shareSequence)
    share = identity
    grant = next
    bindRendered(identity)
    sink.beginShare(identity)
    true
  }

  /**
   * One inbound kind 0/1. [grant] is the grant that traveled with the packet
   * (the transport captured it before reading the body), not a fresh lookup.
   * The payload is admitted only to the exact share bound to that grant, so
   * held or stale media can neither enter a newer share nor revive an old one.
   */
  fun inbound(
    grant: G,
    kind: MirrorWireKind,
    payload: ByteArray,
    isKeyframe: Boolean,
  ): Boolean {
    if (kind != MirrorWireKind.PARAMETER_SETS && kind != MirrorWireKind.FRAME) return false
    val identity = synchronized(lock) {
      if (closed) return false
      val bound = this.grant ?: return false
      if (!sameGrant(bound, grant)) return false
      if (currentGrant()?.let { sameGrant(it, grant) } != true) return false
      share
    } ?: return false
    return sink.submit(identity, kind, payload, isKeyframe)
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

  private fun bindRendered(identity: MirrorShareIdentity) {
    sink.onFirstFrame = { size -> rendered(identity, size) }
    sink.onPictureSizeChanged = { size -> rendered(identity, size) }
  }

  private fun unbindRendered() {
    sink.onFirstFrame = null
    sink.onPictureSizeChanged = null
  }

  private fun isCurrent(captured: G): Boolean =
    currentGrant()?.let { sameGrant(it, captured) } == true

  /**
   * The only acceptance path: a rendered callback whose share identity is
   * still current. The original grant is returned, never a fresh read, and
   * the sequence is monotonic for the bridge's lifetime.
   */
  private fun rendered(identity: MirrorShareIdentity, size: MirrorGeometry.Size) {
    if (!size.width.isFinite() || !size.height.isFinite() ||
      size.width <= 0 || size.height <= 0
    ) {
      return
    }
    val captured = synchronized(lock) {
      if (closed || share !== identity) return
      grant ?: return
    }
    if (!isCurrent(captured)) return
    val render = synchronized(lock) {
      if (closed || share !== identity) return
      val live = grant ?: return
      if (!sameGrant(live, captured)) return
      renderSequence += 1
      MirrorRender(identity, captured, renderSequence, size)
    }
    // A genuine render on this attachment, even at an unchanged size: a
    // replacement view can become ready where the session's size branch
    // would return. This is a notification, never readiness by itself.
    onRender(render)
    accept(render.grant, render.sequence, render.size)
  }
}
