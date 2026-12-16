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
  val displayGeneration: Long,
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

  private var mount: MirrorMount? = null
  @Volatile
  var presentation: MirrorPresentation? = null
    private set
  private var reconciledDisplayGeneration = session.pictureAccess.displayGeneration
  private var closed = false

  private val bridge = MirrorSinkBridge(
    sink,
    currentGrant = { session.pictureAccess.ingress },
    renderGeneration = { session.pictureAccess.ingressGeneration },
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
    capture = session::capturePictureIngress,
    accept = { picture ->
      val packet = picture.inbound
      val ingress = picture.ingress
      if (packet.owner != ingress.grant.owner) return@MirrorLivePictureSink
      if (!bridge.isBound(ingress.grant)) withContext(Dispatchers.Main.immediate) { reconcile() }
      bridge.inbound(ingress.grant, packet.kind, packet.payload, packet.isKeyframe, ingress.submitIfCurrent)
    },
  )

  fun reconcile() {
    if (closed) return
    val displayGeneration = session.pictureAccess.displayGeneration
    if (reconciledDisplayGeneration != displayGeneration) {
      reconciledDisplayGeneration = displayGeneration
      hidePicture()
    }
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

  fun isCurrent(notice: MirrorPictureNotice): Boolean {
    val access = session.pictureAccess
    return presentation === notice.presentation && access.display == notice.grant &&
      access.displayGeneration == notice.displayGeneration && session.lastFrame?.first == notice.frameId
  }

  private fun hidePicture() {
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
