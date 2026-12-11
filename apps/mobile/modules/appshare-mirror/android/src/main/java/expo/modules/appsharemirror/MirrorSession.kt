package expo.modules.appsharemirror

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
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

  /** A later frame of the same share changed size (§5.5, no readiness). */
  var onPictureSizeChanged: ((Int, MirrorGeometry.Size) -> Unit)? = null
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
  private var shareGeneration = 0

  /**
   * Serializes waiter completion and invalidation (§4.3). Every take,
   * install and clear of the pending share holds this mutex, so a frame, a
   * stop and a replacement cannot interleave.
   */
  private val shareMutex = Mutex()

  /** The share request waiting on its first drawn frame (§4.3). */
  private var pendingShare: CompletableDeferred<Unit>? = null
  private var pendingShareGeneration = 0
  private var pane = MirrorGeometry.Size.ZERO
  private var localCursor = true
  private var fps = 60

  // MARK: - Connection (§4.2)

  private fun requireTransport(): MirrorTransport {
    // A missing transport is a failure: nothing may report a Mac connected
    // without the transport confirming it.
    return transport ?: throw MirrorModuleError("notConnected", "The share service is not ready.")
  }

  suspend fun connect(macId: String, macName: String): Map<String, String> {
    val transport = requireTransport()
    connectEpoch += 1
    val epoch = connectEpoch
    connection = Connection.Connecting(macId)
    transport.open(macId)
    if (epoch != connectEpoch) throw MirrorModuleError("superseded", "A newer connect took its place.")
    // Published only after the transport confirms the connection.
    connection = Connection.Connected(macId, macName, "nearby")
    return mapOf("macId" to macId, "macName" to macName)
  }

  suspend fun disconnect() {
    connectEpoch += 1
    // Invalidate the generation, the cache and the view before teardown I/O,
    // so nothing that lands during the close can resurrect the old share.
    invalidateShare(MirrorModuleError("cancelled", "Cancelled."))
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
  }

  // MARK: - Sharing (§4.3)

  private suspend fun beginShare(target: String, send: suspend (MirrorTransport) -> Unit) {
    if (connection !is Connection.Connected) {
      throw MirrorModuleError("notConnected", "Not connected to this Mac.")
    }
    val transport = requireTransport()
    // The waiter is registered before the send, in the same critical
    // section that opens the generation: a frame that arrives inside the
    // send still finds its waiter. A late send never touches the waiter's
    // slot again — completion and invalidation both take it under the mutex.
    val deferred = CompletableDeferred<Unit>()
    val generation = shareMutex.withLock {
      shareGeneration += 1
      val generation = shareGeneration
      pendingShare?.completeExceptionally(
        MirrorModuleError("superseded", "A newer share took its place."),
      )
      pendingShare = deferred
      pendingShareGeneration = generation
      lastFrame = null
      share = Share.Starting(target)
      // The decoder callbacks capture this generation; callbacks from an
      // earlier share are discarded when they arrive.
      decoder.onFirstFrame = { size -> scope.launch { didDrawFirstFrame(size, generation) } }
      decoder.onPictureSizeChanged = { size -> scope.launch { didChangePictureSize(size, generation) } }
      generation
    }
    onShareEnded?.invoke()
    try {
      send(transport)
    } catch (error: Exception) {
      // The send failed: reject that same waiter, unless a replacement
      // already took the slot.
      failPending(matching = generation, error = MirrorModuleError("timeout", "The Mac did not answer in time."))
      throw error
    }
    deferred.await()
  }

  suspend fun shareScreen(displayId: String?) {
    // Kind 216 when the host offers mirror; kind 6 on a Mac with no
    // viewerModes (§7.1). The transport picks by the live window list.
    beginShare("screen") { transport -> transport.send(MirrorWireKind.VIEWER_MODE_REQUEST, null) }
  }

  suspend fun shareWindow(offerId: String, choiceId: String) {
    beginShare("window") { transport -> transport.send(MirrorWireKind.WINDOW_PICKER, null) }
  }

  suspend fun shareWindowId(windowId: Int) {
    beginShare("window") { transport -> transport.send(MirrorWireKind.SELECT_SOURCE, null) }
  }

  suspend fun stopSharing() {
    // Invalidate the generation, the cache and the view before teardown I/O.
    invalidateShare(MirrorModuleError("cancelled", "Cancelled."))
    transport?.send(MirrorWireKind.SELECT_SOURCE, null)
  }

  /**
   * Drops the waiter, the decoder callbacks, the cached frame and the share
   * state, and tells the view to clear. The transport I/O that follows
   * cannot resurrect them. Under the same mutex: a replacement share cannot
   * slip between the invalidation and the stand-down.
   */
  private suspend fun invalidateShare(error: MirrorModuleError) {
    val pending = shareMutex.withLock {
      shareGeneration += 1
      decoder.onFirstFrame = null
      decoder.onPictureSizeChanged = null
      val pending = pendingShare
      pendingShare = null
      lastFrame = null
      share = Share.None
      pending
    }
    pending?.completeExceptionally(error)
    onShareEnded?.invoke()
  }

  /**
   * Rejects the waiter only when it is still this generation's: a late send
   * failure never touches its replacement's slot.
   */
  private suspend fun failPending(matching: Int, error: MirrorModuleError) {
    val pending = shareMutex.withLock {
      if (pendingShareGeneration != matching) return@withLock null
      val pending = pendingShare
      pendingShare = null
      pending
    }
    pending?.completeExceptionally(error)
  }

  private suspend fun didDrawFirstFrame(size: MirrorGeometry.Size, generation: Int) {
    // Only the current generation completes its share; earlier shares were
    // stopped, disconnected or replaced. The waiter is taken under the same
    // mutex that installs and invalidates it.
    val completed = shareMutex.withLock {
      if (generation != shareGeneration) return@withLock null
      val starting = share as? Share.Starting ?: return@withLock null
      val target = if (starting.target == "window") ShareTarget.WINDOW else ShareTarget.SCREEN
      val id = frameId++
      lastFrame = Triple(id, size, target)
      // The share state moves with the picture; emitted once via the setter.
      // Window labels come from the offer decode in a later round.
      share = if (starting.target == "window") {
        Share.SharingWindow("", "", size)
      } else {
        Share.SharingScreen(size)
      }
      val deferred = if (pendingShareGeneration == generation) pendingShare else null
      pendingShare = null
      Triple(id, target, deferred)
    } ?: return
    // Queued behind the state change: the view revalidates the id against
    // the live frame, so a queued event from an ended share is discarded.
    scope.launch { onFirstFrame?.invoke(completed.first, size, completed.second) }
    completed.third?.complete(Unit)
  }

  private suspend fun didChangePictureSize(size: MirrorGeometry.Size, generation: Int) {
    // A later frame of the same share changed size: publish the new share
    // size and apply §5.5 through the view, without replaying readiness.
    val updated = shareMutex.withLock {
      if (generation != shareGeneration) return@withLock null
      share = when (val current = share) {
        is Share.SharingScreen -> Share.SharingScreen(size)
        is Share.SharingWindow -> Share.SharingWindow(current.app, current.title, size)
        else -> return@withLock null
      }
      val last = lastFrame ?: return@withLock null
      lastFrame = Triple(last.first, size, last.third)
      last.first
    } ?: return
    scope.launch { onPictureSizeChanged?.invoke(updated, size) }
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
