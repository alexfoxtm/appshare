package expo.modules.appsharemirror

import android.content.Context
import kotlinx.coroutines.channels.ReceiveChannel

/**
 * The minimum Android-only stand-ins the pure session sources compile
 * against. None is driven by the session tests: they build the session with
 * the pure MirrorHomeBinding.createSession overload and a JVM fake decoder.
 */

internal object MirrorLiveActivation {
  const val META_DATA = "AppShareMirrorLiveEnabled"

  fun enabled(context: Context): Boolean = false
}

/** The view is Android UI; only its type appears in the pure sources. */
internal class AppShareMirrorView

/** Only MirrorPictureBinding.surfaceHost names it, and no session test calls that. */
internal class MirrorSurfaceController(
  host: AppShareMirrorView,
  sink: MirrorHevcDecoder,
  ledger: MirrorAttachmentLedger,
  onBorrowChanged: (Any, Boolean) -> Unit = { _, _ -> },
  canBorrow: () -> Boolean = { true },
)

/** The Terminal registry the Home binding consults; the Mirror tests never start one. */
internal object HomeTerminalRegistry {
  fun bindModule(module: Any, resumed: Boolean) = Unit
  fun acceptsStart(module: Any): Boolean = true
  fun destroy(module: Any) = Unit
}

internal class MirrorAttachmentLedger {
  private val waiters = HashMap<Any, (Boolean) -> Unit>()
  private val retained = HashMap<Any, Any>()

  fun register(token: Any, onOutcome: (Boolean) -> Unit) {
    waiters[token] = onOutcome
  }

  fun released(token: Any, success: Boolean) {
    waiters.remove(token)?.invoke(success)
  }

  fun retire(token: Any) {
    waiters.remove(token)
  }

  fun retain(token: Any, handles: Any) {
    retained[token] = handles
  }

  fun pending(token: Any): Boolean = waiters.containsKey(token)
  fun retained(token: Any): Any? = retained[token]
}

sealed class MirrorDecoderError {
  data class NoDecoder(val width: Int, val height: Int) : MirrorDecoderError()
  data class CodecFailed(val fatal: Boolean, val code: Int, val reason: String) : MirrorDecoderError()
}

/** Only the Context overload of MirrorHomeBinding constructs it; the tests never do. */
internal class MirrorHevcDecoder : MirrorSink, MirrorFrameDecoder by UnavailableFrameDecoder() {
  override val attachmentLedger: MirrorAttachmentLedger
    get() = throw UnsupportedOperationException("fixture decoder")
  override fun shutdown(onReleased: ((Boolean) -> Unit)?): Boolean = true
  override fun beginShare(share: Any) = Unit
  override fun endShare(share: Any): Boolean = true
  override fun submit(share: Any, kind: MirrorWireKind, payload: ByteArray, keyframe: Boolean?): Boolean =
    false
  override var onRendered: MirrorRenderObserver? = null
  override var onKeyframeRequest: (() -> Unit)? = null
  override var onTerminalError: ((MirrorDecoderError) -> Unit)? = null
}

internal interface MirrorAudioDevice {
  fun permitted(): Boolean
  fun acquire(interrupted: () -> Unit): AutoCloseable
  suspend fun play(
    scope: String, id: String, data: ReceiveChannel<ByteArray>, current: () -> Boolean,
  )
  suspend fun record(current: () -> Boolean, send: suspend (ByteArray, Double) -> Unit)
}

internal class AndroidMirrorAudio(private val context: Context) : MirrorAudioDevice {
  override fun permitted(): Boolean = false
  override fun acquire(interrupted: () -> Unit): AutoCloseable = AutoCloseable {}
  override suspend fun play(
    scope: String, id: String, data: ReceiveChannel<ByteArray>, current: () -> Boolean,
  ) = Unit
  override suspend fun record(current: () -> Boolean, send: suspend (ByteArray, Double) -> Unit) = Unit
}
