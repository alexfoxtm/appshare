package expo.modules.appsharemirror

import android.content.Context

/**
 * Harness-owned seams for the Android-only boundary, compiled in place of
 * the real Android files (which need the framework and are excluded from
 * the soak closure). Every stub is inert:
 *
 * - [MirrorLiveActivation] is off, so MirrorHomeBinding.createSession never
 *   consults the package manager or constructs a decoder; the soak drives a
 *   plain [MirrorSession] with a fake [MirrorTransport], exactly like the
 *   in-repo owner tests.
 * - [MirrorHevcDecoder], [MirrorAttachmentLedger], [MirrorDecoderError],
 *   [AppShareMirrorView] and [MirrorSurfaceController] exist only as types
 *   so MirrorPictureBinding/MirrorSinkBridge compile; the soak never binds a
 *   picture, mounts a surface, or decodes a frame.
 *
 * No retry, ownership, or backoff behavior is reimplemented here: the
 * reconnect owner under test is the real MirrorSession.
 */
internal object MirrorLiveActivation {
  fun enabled(context: Context): Boolean = false
}

internal class MirrorAttachmentLedger

sealed class MirrorDecoderError {
  data object Generic : MirrorDecoderError()
}

internal class MirrorHevcDecoder : MirrorSink, MirrorFrameDecoder {
  override val attachmentLedger = MirrorAttachmentLedger()
  override fun shutdown(onReleased: ((Boolean) -> Unit)?): Boolean = false
  override fun beginShare(share: Any) {}
  override fun endShare(share: Any): Boolean = false
  override fun submit(share: Any, kind: MirrorWireKind, payload: ByteArray, keyframe: Boolean?): Boolean = false
  override var onRendered: MirrorRenderObserver? = null
  override var onKeyframeRequest: (() -> Unit)? = null
  override var onTerminalError: ((MirrorDecoderError) -> Unit)? = null
  override val pictureSize: MirrorGeometry.Size? = null
  override var onPictureSizeChanged: ((MirrorGeometry.Size) -> Unit)? = null
  override var onFirstFrame: ((MirrorGeometry.Size) -> Unit)? = null
  override fun decode(data: ByteArray, kind: MirrorWireKind): Boolean = false
  override suspend fun requestKeyframe() {}
}

internal class AppShareMirrorView

internal class MirrorSurfaceController(
  host: Any,
  sink: Any,
  ledger: Any,
  onBorrowChanged: (Any, Boolean) -> Unit,
  canBorrow: () -> Boolean,
)
