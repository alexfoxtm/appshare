package expo.modules.appsharemirror

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

internal class MirrorMount(
  val deliver: (MirrorPictureNotice) -> Unit,
  val hide: () -> Unit,
  /** Keep the last drawn frame, dimmed, for this many nanoseconds at most. */
  val hold: (Long) -> Unit = {},
)

/**
 * The view-owned facts of one visible presentation. They are written only by
 * the exact view that owns [mount] and read under the session lock, so a stale
 * mount can never vouch for a newer one. [visible] and [displayedFrameId] are
 * cleared synchronously when the picture is hidden; only republishing is
 * deferred.
 */
internal class MirrorPresentation(val attachment: Any, val mount: MirrorMount) {
  /** The frame this view confirmed showing; null before the first show. */
  @Volatile var displayedFrameId: Int? = null
  /** The connection that frame belongs to; only a same-owner picture may hold it. */
  @Volatile var drawnOwner: Int? = null
  /** The decoder readiness that frame was produced under. */
  @Volatile var displayedReadiness: Long = 0
  @Volatile var visible: Boolean = false
  @Volatile var focused: Boolean = false
}

internal data class MirrorPictureNotice(
  val grant: MirrorSession.PictureGrant,
  val presentation: MirrorPresentation,
  val frameId: Int,
  val kind: Kind,
  val size: MirrorGeometry.Size,
  val target: MirrorSession.ShareTarget,
  val displayGeneration: Long,
  /** Decoder readiness this notice was delivered under; a later loss retires it. */
  val readiness: Long = 0,
) {
  enum class Kind { FIRST, REHOST, RESIZE }
}

/** Keep the latest dimensions without losing a first or rehost notice during layout. */
internal class MirrorReadinessStage {
  private var pending: MirrorPictureNotice? = null

  fun offer(notice: MirrorPictureNotice) {
    val old = pending
    pending = if (old != null && old.presentation === notice.presentation &&
      old.frameId == notice.frameId && old.displayGeneration == notice.displayGeneration &&
      notice.kind == MirrorPictureNotice.Kind.RESIZE
    ) notice.copy(kind = old.kind) else notice
  }

  fun take(pane: MirrorGeometry.Size, current: (MirrorPictureNotice) -> Boolean): MirrorPictureNotice? {
    val notice = pending ?: return null
    if (!current(notice)) {
      clear()
      return null
    }
    if (!MirrorGeometry.isDrawable(pane, notice.size)) return null
    clear()
    return notice
  }

  fun clear() {
    pending = null
  }
}

/** Owned by one native session and installed before the first live connection. */
internal class MirrorPictureBinding(
  private val session: MirrorSession,
  private val sink: MirrorSink,
) {
  val attachments get() = sink.attachmentLedger

  /** Exact decoder/attachment readiness; a loss moves it synchronously. */
  val readiness: Long get() = (sink as? MirrorReadinessSink)?.readinessGeneration ?: 0
  val uninterruptedSince: Long get() = (sink as? MirrorReadinessSink)?.uninterruptedSince ?: readiness

  /** The decoder is waiting for its own keyframe after a loss or at start. */
  val recovering: Boolean get() = (sink as? MirrorRecoverySink)?.isRecovering == true

  private var mount: MirrorMount? = null
  @Volatile
  var presentation: MirrorPresentation? = null
    private set
  private var reconciledDisplayGeneration = session.pictureAccess.displayGeneration
  private var closed = false
  /** The one held frame of a replaced picture; see [MirrorOpeningHold]. */
  private val openingHold = MirrorOpeningHold()

  private val bridge = MirrorSinkBridge(
    sink,
    currentGrant = { session.pictureAccess.ingress },
    renderGeneration = { session.pictureAccess.ingressGeneration },
    controlRevision = { session.controlRenderRevision },
    readiness = { readiness },
    accept = { grant, render, sequence ->
      presentation?.takeIf { it.attachment === render.attachment }?.let {
        session.acceptRendered(grant, it, sequence, render)
      }
    },
    sendKeyframeRequest = { grant ->
      presentation?.let { session.requestPictureKeyframe(grant, it, MirrorKeyframeReason.RECOVERY) }
    },
    onTerminalError = { grant ->
      presentation?.let { session.failPicture(grant, it) }
    },
  )

  private val syncLoss: (Long) -> Unit = { displaced ->
    presentation?.let {
      // Only the state shown under the displaced readiness is stale; a newer
      // confirmed frame is not this late notification's to clear.
      if (it.displayedReadiness == displaced) {
        it.visible = false
        it.displayedFrameId = null
        it.drawnOwner = null
        it.displayedReadiness = 0
      }
      session.readinessDisplaced(it, displaced)
    }
  }

  init {
    (sink as? MirrorSyncLossSink)?.onSyncLoss = syncLoss
    session.installPictureBinding(this)
  }

  val pictureSink = MirrorLivePictureSink(
    capture = session::capturePictureIngress,
    accept = { picture ->
      val packet = picture.inbound
      val ingress = picture.ingress
      if (packet.owner != ingress.grant.owner) return@MirrorLivePictureSink
      if (!bridge.isBound(ingress.grant)) withContext(Dispatchers.Main.immediate) { reconcile() }
      bridge.inbound(
        ingress.grant, packet.kind, packet.payload, packet.isKeyframe, ingress.submitIfCurrent,
        MirrorAdmission(ingress.ingressGeneration, ingress.controlRevision),
      )
    },
  )

  fun reconcile() {
    if (closed) return
    val access = session.pictureAccess
    val displayGeneration = access.displayGeneration
    val remaining = session.pictureOpeningRemainingNanos(access)
    if (reconciledDisplayGeneration != displayGeneration) {
      reconciledDisplayGeneration = displayGeneration
      if (!openingHold.isHolding && remaining != null &&
        MirrorOpeningHold.admits(
          presentation?.drawnOwner != null, access.ingress?.owner, presentation?.drawnOwner,
        ) && openingHold.begin(access.ingress!!.owner, remaining)
      ) {
        // The last drawn frame stays, dimmed and never interactive, until the
        // next picture draws or the opening's own deadline passes.
        clearShown()
        mount?.hold?.invoke(remaining)
      } else if (!openingHold.isHolding) {
        hidePicture()
      }
    }
    if (openingHold.isHolding &&
      openingHold.keep(access.ingress?.owner, remaining) == MirrorOpeningHold.Decision.RELEASE
    ) {
      hidePicture()
    }
    bridge.reconcile { access.let { it.ingress ?: it.display } }
  }

  fun mount(next: MirrorMount) {
    if (closed) return
    openingHold.release()
    hidePicture()
    // A new mount has no presented pixels yet: keep it unavailable until its
    // first current delivery, even when the view retains a picture.
    next.hide()
    presentation = null
    mount = next
    session.surfacePresentationChanged(null)
  }

  fun unmount(old: MirrorMount) {
    if (mount !== old) return
    openingHold.release()
    hidePicture()
    presentation = null
    mount = null
    session.surfacePresentationChanged(null)
  }

  fun ownsMount(owner: MirrorMount): Boolean = !closed && mount === owner

  /** Drops a held frame now: the app left the front or the surface is gone. */
  fun releaseHeldPicture() {
    if (openingHold.release() == MirrorOpeningHold.Decision.RELEASE) mount?.hide?.invoke()
  }

  /** The next picture drew over the held one: the hold is over, its pixels stay. */
  fun drawnHeldPicture() {
    openingHold.drawn()
  }

  fun borrowChanged(owner: MirrorMount, attachment: Any, borrowed: Boolean) {
    if (!ownsMount(owner)) return
    if (borrowed) {
      // A new attachment is not a new picture: a held frame keeps its pixels
      // until the next one draws or the opening's deadline passes.
      clearShown()
      if (!openingHold.isHolding) mount?.hide?.invoke()
      presentation = MirrorPresentation(attachment, owner)
    } else if (presentation?.attachment === attachment) {
      openingHold.release()
      hidePicture()
      presentation = null
    } else {
      return
    }
    session.surfacePresentationChanged(presentation)
  }

  fun surfaceHost(view: AppShareMirrorView, owner: MirrorMount): MirrorSurfaceController? {
    if (closed) return null
    val decoder = sink as? MirrorHevcDecoder ?: return null
    check(session.decoder === decoder)
    return MirrorSurfaceController(
      view, decoder, attachments,
      onBorrowChanged = { attachment, borrowed -> borrowChanged(owner, attachment, borrowed) },
      canBorrow = { ownsMount(owner) },
      // The surface's own timer must end this hold, not only its pixels.
      onHoldExpired = { releaseHeldPicture() },
      onHoldDrawn = { drawnHeldPicture() },
    )
  }

  fun isCurrent(notice: MirrorPictureNotice): Boolean {
    val access = session.pictureAccess
    return presentation === notice.presentation && access.display == notice.grant &&
      access.displayGeneration == notice.displayGeneration && session.lastFrame?.first == notice.frameId &&
      notice.readiness == readiness
  }

  /** Forces one fresh report for the current picture, even at an unchanged size. */
  fun requestRenderReport() {
    (sink as? MirrorReadinessSink)?.requestRenderReport()
  }

  private fun hidePicture() {
    clearShown()
    mount?.hide?.invoke()
  }

  /** Clears the shown state; the surface itself keeps or drops its pixels. */
  private fun clearShown() {
    presentation?.let {
      it.visible = false
      it.displayedFrameId = null
      it.drawnOwner = null
      it.displayedReadiness = 0
    }
  }

  fun shutdown(onReleased: (Boolean) -> Unit) {
    if (closed) return
    closed = true
    openingHold.release()
    hidePicture()
    mount = null
    presentation = null
    (sink as? MirrorSyncLossSink)?.takeIf { it.onSyncLoss === syncLoss }?.onSyncLoss = null
    bridge.close()
    var completed = false
    val complete: (Boolean) -> Unit = {
      if (!completed) {
        completed = true
        onReleased(it)
      }
    }
    if (!sink.shutdown(complete)) complete(false)
  }
}
