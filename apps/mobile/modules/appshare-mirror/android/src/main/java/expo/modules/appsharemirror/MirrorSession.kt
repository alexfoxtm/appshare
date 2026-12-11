package expo.modules.appsharemirror

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import org.json.JSONObject

/**
 * The module's session: one connection at a time (§4). Owns the connection
 * and share state machines, the transport and decoder seams, and the kind 9
 * sender. The view owns the zoom state and reports pane changes here; this
 * is the only place a kind 9 goes out, and only on a pane, frame-rate or
 * pointer-flag change — never from a zoom, pinch or pan (§6).
 */
class MirrorSession(decoder: MirrorFrameDecoder = UnavailableFrameDecoder()) {
  sealed interface Connection {
    data object Idle : Connection
    data class Connecting(val macId: String) : Connection
    data class Connected(val macId: String, val macName: String, val route: String) : Connection
    data class Reconnecting(val macId: String, val attempt: Int) : Connection
    data class Closed(
      val macId: String,
      val reason: String,
      val message: String?,
      val willRetry: Boolean,
    ) : Connection
  }

  sealed interface Share {
    data object None : Share
    data class Starting(val target: String) : Share
    data class SharingScreen(val picture: MirrorGeometry.Size) : Share
    data class SharingWindow(val app: String, val title: String, val picture: MirrorGeometry.Size) : Share
    data object Switching : Share
    data class Ended(val reason: String) : Share
  }

  enum class ShareTarget { SCREEN, WINDOW }

  data class Sources(
    val screenOffered: Boolean = false,
    val displayId: String? = null,
    val canControl: Boolean = false,
    val windowOffered: Boolean = false,
  )

  var connection: Connection = Connection.Idle
    private set(value) {
      if (value != field) {
        field = value
        onConnection?.invoke(value)
      }
    }
  var share: Share = Share.None
    private set(value) {
      if (value != field) {
        field = value
        onShare?.invoke(value)
      }
    }
  var sources: Sources = Sources()
    set(value) {
      field = value
      onSources?.invoke(value)
    }

  var onConnection: ((Connection) -> Unit)? = null
  var onShare: ((Share) -> Unit)? = null
  var onSources: ((Sources) -> Unit)? = null

  /** First frame of the current share, with the share's target (§4.4). */
  var onFirstFrame: ((Int, MirrorGeometry.Size, ShareTarget) -> Unit)? = null
  var onShareEnded: (() -> Unit)? = null

  /**
   * The first frame of the live share, kept so a view that mounts onto a
   * running share gets both events with no new frame needed (§4.4).
   */
  var lastFrame: Triple<Int, MirrorGeometry.Size, ShareTarget>? = null
    private set
  private var frameId = 0

  var transport: MirrorTransport? = null
  val decoder: MirrorFrameDecoder = decoder

  private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
  private var connectEpoch = 0
  private var pane = MirrorGeometry.Size.ZERO
  private var localCursor = true
  private var fps = 60

  init {
    decoder.onFirstFrame = { size -> didDrawFirstFrame(size) }
  }

  // MARK: - Connection (§4.2)

  suspend fun connect(macId: String, macName: String): Map<String, String> {
    connectEpoch += 1
    val epoch = connectEpoch
    connection = Connection.Connecting(macId)
    transport?.open(macId)
    if (epoch != connectEpoch) throw MirrorModuleError("superseded", "A newer connect took its place.")
    connection = Connection.Connected(macId, macName, "nearby")
    return mapOf("macId" to macId, "macName" to macName)
  }

  suspend fun disconnect() {
    connectEpoch += 1
    transport?.close()
    when (val current = connection) {
      is Connection.Connected -> connection = Connection.Closed(
        current.macId, "userDisconnected", null, false,
      )
      is Connection.Connecting -> connection = Connection.Closed(
        current.macId, "userDisconnected", null, false,
      )
      is Connection.Reconnecting -> connection = Connection.Closed(
        current.macId, "userDisconnected", null, false,
      )
      else -> Unit
    }
    share = Share.None
    lastFrame = null
  }

  // MARK: - Sharing (§4.3)

  suspend fun shareScreen(displayId: String?) {
    checkConnected()
    share = Share.Starting("screen")
    // Kind 216 when the host offers mirror; kind 6 on a Mac with no
    // viewerModes (§7.1). The transport picks by the live window list.
    transport?.send(MirrorWireKind.VIEWER_MODE_REQUEST, null)
  }

  suspend fun shareWindow(offerId: String, choiceId: String) {
    checkConnected()
    share = Share.Starting("window")
    transport?.send(MirrorWireKind.WINDOW_PICKER, null)
  }

  suspend fun shareWindowId(windowId: Int) {
    checkConnected()
    share = Share.Starting("window")
    transport?.send(MirrorWireKind.SELECT_SOURCE, null)
  }

  suspend fun stopSharing() {
    transport?.send(MirrorWireKind.SELECT_SOURCE, null)
    share = Share.None
    lastFrame = null
    onShareEnded?.invoke()
  }

  private fun checkConnected() {
    if (connection !is Connection.Connected) {
      throw MirrorModuleError("notConnected", "Not connected to this Mac.")
    }
  }

  private fun didDrawFirstFrame(size: MirrorGeometry.Size) {
    val target = when (val current = share) {
      is Share.Starting -> if (current.target == "window") ShareTarget.WINDOW else ShareTarget.SCREEN
      is Share.SharingWindow -> ShareTarget.WINDOW
      else -> ShareTarget.SCREEN
    }
    val id = frameId++
    lastFrame = Triple(id, size, target)
    scope.launch { onFirstFrame?.invoke(id, size, target) }
  }

  // MARK: - Pane changes (§5.5, §6)

  /**
   * The view's bounds changed. Sends kind 9 with the new pane — and nothing
   * else. Zoom commands, pinches and pans never come through here.
   */
  fun paneDidChange(pane: MirrorGeometry.Size, fps: Int, localCursor: Boolean) {
    val changed = pane != this.pane || fps != this.fps || localCursor != this.localCursor
    this.pane = pane
    this.fps = fps
    this.localCursor = localCursor
    if (!changed || connection !is Connection.Connected) return
    val message = mirrorViewportMessage(pane, localCursor, fps) ?: return
    val payload = JSONObject()
      .put("width", message.width)
      .put("height", message.height)
      .put("localCursor", message.localCursor)
      .put("fps", message.fps)
      .toString()
      .toByteArray()
    val transport = transport ?: return
    scope.launch { transport.send(MirrorWireKind.VIEWPORT, payload) }
  }

  /** A touch aimed at the Mac, already mapped back through zoom and pan. */
  fun sendInput(payload: ByteArray?) {
    if (connection !is Connection.Connected) return
    val transport = transport ?: return
    scope.launch { transport.send(MirrorWireKind.INPUT, payload) }
  }
}

/** Rejected promises carry one of these (`code` + a line safe to show). */
class MirrorModuleError(val code: String, override val message: String) : Exception(message)
