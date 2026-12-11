package expo.modules.appsharemirror

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

internal class MirrorMount(
  val deliver: (MirrorPictureNotice) -> Unit,
  val hide: () -> Unit,
)

internal class MirrorPresentation(val attachment: Any, val mount: MirrorMount)

internal data class MirrorPictureNotice(
  val grant: MirrorSession.PictureGrant,
  val presentation: MirrorPresentation,
  val frameId: Int,
  val kind: Kind,
  val size: MirrorGeometry.Size,
  val target: MirrorSession.ShareTarget,
) {
  enum class Kind { FIRST, REHOST, RESIZE }
}

/** Keep the latest dimensions without losing a first or rehost notice during layout. */
internal class MirrorReadinessStage {
  private var pending: MirrorPictureNotice? = null

  fun offer(notice: MirrorPictureNotice) {
    val old = pending
    pending = if (old != null && old.presentation === notice.presentation &&
      old.frameId == notice.frameId && notice.kind == MirrorPictureNotice.Kind.RESIZE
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

/** Owned by one session. The dormant module never installs it. */
internal class MirrorPictureBinding(
  private val session: MirrorSession,
  private val sink: MirrorSink,
) {
  val attachments get() = sink.attachmentLedger

  private var mount: MirrorMount? = null
  @Volatile
  var presentation: MirrorPresentation? = null
    private set
  private var shownGrant: MirrorSession.PictureGrant? = null
  private var closed = false

  private val bridge = MirrorSinkBridge(
    sink,
    currentGrant = { session.pictureAccess.ingress },
    accept = { grant, render, sequence ->
      presentation?.takeIf { it.attachment === render.attachment }?.let {
        session.acceptRendered(grant, it, sequence, render)
      }
    },
    sendKeyframeRequest = { grant ->
      presentation?.let { session.requestPictureKeyframe(grant, it) }
    },
    onTerminalError = { grant ->
      presentation?.let { session.failPicture(grant, it) }
    },
  )

  init {
    session.installPictureBinding(this)
  }

  val pictureSink = MirrorLivePictureSink(
    grant = session::pictureGrant,
    accept = { picture ->
      val packet = picture.inbound
      if (packet.owner != picture.grant.owner) return@MirrorLivePictureSink
      if (!bridge.isBound(picture.grant)) withContext(Dispatchers.Main.immediate) { reconcile() }
      bridge.inbound(picture.grant, packet.kind, packet.payload, packet.isKeyframe)
    },
  )

  fun reconcile() {
    if (closed) return
    if (shownGrant != null && shownGrant != session.pictureAccess.display) hidePicture()
    bridge.reconcile { session.pictureAccess.let { it.ingress ?: it.display } }
  }

  fun mount(next: MirrorMount) {
    if (closed) return
    hidePicture()
    presentation = null
    mount = next
  }

  fun unmount(old: MirrorMount) {
    if (mount !== old) return
    hidePicture()
    presentation = null
    mount = null
  }

  fun ownsMount(owner: MirrorMount): Boolean = !closed && mount === owner

  fun borrowChanged(owner: MirrorMount, attachment: Any, borrowed: Boolean) {
    if (!ownsMount(owner)) return
    if (borrowed) {
      hidePicture()
      presentation = MirrorPresentation(attachment, owner)
    } else if (presentation?.attachment === attachment) {
      hidePicture()
      presentation = null
    }
  }

  fun surfaceHost(view: AppShareMirrorView, owner: MirrorMount): MirrorSurfaceController? {
    if (closed) return null
    val decoder = sink as? MirrorHevcDecoder ?: return null
    check(session.decoder === decoder)
    return MirrorSurfaceController(
      view, decoder, attachments,
      onBorrowChanged = { attachment, borrowed -> borrowChanged(owner, attachment, borrowed) },
      canBorrow = { ownsMount(owner) },
    )
  }

  fun isCurrent(notice: MirrorPictureNotice): Boolean =
    presentation === notice.presentation && session.pictureAccess.display == notice.grant &&
      session.lastFrame?.first == notice.frameId

  fun expose(notice: MirrorPictureNotice): Boolean {
    if (!isCurrent(notice)) return false
    shownGrant = notice.grant
    return true
  }

  private fun hidePicture() {
    shownGrant = null
    mount?.hide?.invoke()
  }

  fun shutdown(onReleased: (Boolean) -> Unit) {
    if (closed) return
    closed = true
    hidePicture()
    mount = null
    presentation = null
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
