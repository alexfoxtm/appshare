package expo.modules.appsharemirror

import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.json.JSONObject

/**
 * Wire kinds the module speaks (from `StreamMessage.Kind` on the host).
 * The module invents no second wire protocol: every outbound message uses
 * one of these kinds, with the host's own field names.
 */
enum class MirrorWireKind(val value: Int) {
  PARAMETER_SETS(0), // in: HEVC parameter sets
  FRAME(1), // in: one HEVC access unit, length-prefixed NALs (hvcC style)
  WINDOW_LIST(2), // in: windows, the offer, lock state
  SELECT_SOURCE(6), // out: what to stream
  INPUT(8), // out: pointer, scroll, text or key aimed at the stream
  VIEWPORT(9), // out: the pane size and wanted rate — §6 rules it
  CURSOR_SHAPE(14), // in: the Mac's current cursor image
  WINDOW_COMMAND(15), // never sent by this contract
  HOST_SETTINGS(16), // in: settings state
  CHANGE_SETTINGS(17), // out: one control's fields plus a token
  MAC_INFO(18), // in: who this Mac is, signed
  PAIR_RESULT(20), // in: the answer to the pairing code
  PAIRING_WANTED(21), // out: "show your pairing code"
  GOODBYE(22), // in: why the host is closing this session
  HELLO(23), // out, first: who this device is
  MAC_POINTER(26), // in: where the Mac's pointer is
  NEXT_DISPLAY(47), // out: move the Desktop to the next display
  KEYFRAME_REQUEST(44), // out: this picture was interrupted, send a keyframe
  WINDOW_PICKER(202), // out: ask for / choose from the window list
  VIEWER_MODE_REQUEST(216), // out: mode "mirror" with display and control
}

/**
 * A kind 9 `Viewport` as this module sends it (§6). `scale`,
 * `fitSharedWindow` and `virtualDesktopCustom` are never carried: nothing in
 * this contract resizes a Mac window. The pane goes out when it changes
 * size, when the wanted frame rate changes, and when the local pointer flag
 * changes — never from `fit`, `setZoom`, `zoomBy`, a pinch or a pan, and
 * never a kind 15 alongside it.
 */
data class MirrorViewportMessage(
  val width: Double,
  val height: Double,
  val localCursor: Boolean?,
  val fps: Int?,
)

/** Composes the kind 9 the module sends. Null while the pane has no size. */
fun mirrorViewportMessage(
  pane: MirrorGeometry.Size,
  localCursor: Boolean,
  fps: Int,
): MirrorViewportMessage? {
  if (!pane.width.isFinite() || !pane.height.isFinite() || pane.width <= 0 || pane.height <= 0) {
    return null
  }
  return MirrorViewportMessage(
    width = pane.width.coerceIn(1.0, 16384.0),
    height = pane.height.coerceIn(1.0, 16384.0),
    localCursor = localCursor,
    fps = fps.coerceIn(24, 120),
  )
}

/**
 * A touch aimed at the Mac, encoded as the host's `InputEvent` (kind 8).
 * Positions and deltas are fractions of the streamed frame (0…1), so the
 * host maps them onto the source wherever the Mac window sits (`Input.swift`).
 * The JSON matches the host decoder exactly: `{"pointer":{"_0":action,…}}`
 * and `{"scroll":{"x":…,"y":…,"dx":…,"dy":…}}`. A tap is leftDown + leftUp;
 * a hold sends nothing new — the down stays held. A later round binds the
 * offer-driven cases (text, key, gestures); pointer and scroll are fixed.
 */
sealed interface MirrorInput {
  data class Pointer(val action: String, val x: Double, val y: Double) : MirrorInput
  data class Scroll(val x: Double, val y: Double, val dx: Double, val dy: Double) : MirrorInput

  fun payload(): ByteArray {
    val json = JSONObject()
    when (this) {
      is Pointer -> json.put(
        "pointer",
        JSONObject().put("_0", action).put("x", x).put("y", y),
      )
      is Scroll -> json.put(
        "scroll",
        JSONObject().put("x", x).put("y", y).put("dx", dx).put("dy", dy),
      )
    }
    return json.toString().toByteArray()
  }
}

/**
 * The transport seam: TLS to the Mac's pinned key, hello first (kind 23),
 * then kinds 2, 16 and 18 in. Later rounds put the socket here; the module
 * only speaks in [MirrorWireKind] and never in a second protocol.
 *
 * The session relies on three things:
 * - `open` returns or throws in bounded time.
 * - An `open` that throws leaves no connection active.
 * - `close` is safe to call when nothing is open, and twice in a row.
 */
interface MirrorTransport {
  /** Open the session to the Mac. The transport sends kind 23 first. */
  suspend fun open(macId: String)
  suspend fun close()

  /** One JSON message out. Kind 15 is refused: it never leaves this module. */
  suspend fun send(kind: MirrorWireKind, payload: ByteArray?)

  var onMessage: ((MirrorWireKind, ByteArray) -> Unit)?
  var onClose: ((MirrorGoodbye) -> Unit)?
}

data class MirrorGoodbye(
  /** The host's own line for the person, shown as written. */
  val message: String?,
  /**
   * Whether the module may reconnect by itself (sleep, restart, a route
   * change) or the close is final until the caller connects again.
   */
  val mayReconnect: Boolean,
)

/**
 * The HEVC decoder seam. The native HEVC decoder is not in this repo: the
 * view draws through this interface, and a stub reports no picture until a
 * decoder lands. `requestKeyframe` sends kind 44, at most once a second per
 * interruption, when the picture was interrupted.
 */
interface MirrorFrameDecoder {
  /** The latest decoded picture's stream size in pixels. Null: draw nothing. */
  val pictureSize: MirrorGeometry.Size?

  /** Feed one kind 0/1 payload. True when a frame came out of it. */
  fun decode(data: ByteArray, kind: MirrorWireKind): Boolean

  /**
   * A later frame of the same share changed size. Not readiness: the view
   * applies §5.5 to its current zoom and pan.
   */
  var onPictureSizeChanged: ((MirrorGeometry.Size) -> Unit)?
  suspend fun requestKeyframe()
  var onFirstFrame: ((MirrorGeometry.Size) -> Unit)?
}

/**
 * Round 1 stand-in: no decoder, no picture, no drawing. `getViewport()`
 * reports the empty viewport and commands resolve against it, so the zoom
 * model is testable end to end before the decoder lands.
 */
class UnavailableFrameDecoder : MirrorFrameDecoder {
  override val pictureSize: MirrorGeometry.Size? = null
  override var onPictureSizeChanged: ((MirrorGeometry.Size) -> Unit)? = null
  override var onFirstFrame: ((MirrorGeometry.Size) -> Unit)? = null
  private val mutex = Mutex()
  private var lastKeyframeRequest = 0L
  var keyframeRequests = 0
    private set

  override fun decode(data: ByteArray, kind: MirrorWireKind): Boolean = false

  override suspend fun requestKeyframe() {
    mutex.withLock {
      // At most one kind 44 a second per interruption (§7.1).
      val now = System.currentTimeMillis()
      if (now - lastKeyframeRequest < 1000) return
      lastKeyframeRequest = now
      keyframeRequests += 1
    }
  }
}
