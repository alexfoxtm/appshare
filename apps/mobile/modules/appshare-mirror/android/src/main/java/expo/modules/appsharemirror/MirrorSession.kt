package expo.modules.appsharemirror

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import expo.modules.kotlin.exception.CodedException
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
   * Flushes a held pointer's release on the current connection. The view
   * sets this in `attach` (and clears it in `detach`); `connect` awaits it
   * on the old connection before the replacement opens.
   */
  var onFlushPointerRelease: (suspend () -> Unit)? = null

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

  /** The epoch whose `connect` published `connected`. Zero before the first one. */
  private var connectedEpoch = 0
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
    // Flush a held pointer first: while the old connection still owns the
    // state, the view's cached release is sent — and awaited — on it.
    // Publishing `connecting` first would drop the release at the
    // connection check, leaving the old Mac's button down. The epoch bump
    // below retires the share atomically with admission closing.
    if (shareMutex.withLock { share != Share.None || pendingShare != null }) {
      onFlushPointerRelease?.invoke()
    }
    val (epoch, displaced) = shareMutex.withLock {
      connectEpoch += 1
      // A second connect retires the current share in the same critical
      // section as the epoch bump: admission closes and the share is gone
      // together, before any I/O.
      val displaced = retireShareLocked()
      connection = Connection.Connecting(macId)
      Pair(connectEpoch, displaced)
    }
    displaced?.completeExceptionally(MirrorModuleError("cancelled", "Cancelled."))
    // The view is already cleared by the flush when a share was live — the
    // press included — and the retire above dropped its waiter, callbacks
    // and cache. Nothing left to clear here.
    try {
      transport.open(macId)
    } catch (error: MirrorModuleError) {
      failOpen(epoch, macId)
      throw error
    } catch (error: Exception) {
      failOpen(epoch, macId)
      throw MirrorModuleError("timeout", "The Mac did not answer in time.", error)
    }
    return shareMutex.withLock {
      if (connectEpoch != epoch) {
        throw MirrorModuleError("superseded", "A newer connect took its place.")
      }
      // Published only after the transport confirms the connection, and the
      // admission opens together with it.
      connection = Connection.Connected(macId, macName, "nearby")
      connectedEpoch = epoch
      mapOf("macId" to macId, "macName" to macName)
    }
  }

  /**
   * A failed `open` never leaves the connection at `connecting`: when the
   * epoch still owns the state, publish `closed` with reason `timeout` and
   * no retry. A `connect` or `disconnect` that started during the open owns
   * the state now, and this completion publishes nothing.
   */
  private suspend fun failOpen(epoch: Int, macId: String) {
    shareMutex.withLock {
      if (connectEpoch == epoch) {
        connection = Connection.Closed(macId, "timeout", null, false)
      }
    }
  }

  suspend fun disconnect() {
    var owned = 0
    var macId: String? = null
    val pending = shareMutex.withLock {
      connectEpoch += 1
      owned = connectEpoch
      macId = when (val current = connection) {
        is Connection.Connected -> current.macId
        is Connection.Connecting -> current.macId
        is Connection.Reconnecting -> current.macId
        else -> null
      }
      retireShareLocked()
    }
    pending?.completeExceptionally(MirrorModuleError("cancelled", "Cancelled."))
    onShareEnded?.invoke()
    try {
      transport?.close()
    } catch (error: CancellationException) {
      throw error
    } catch (error: Throwable) {
      // A close that fails is still a close.
    }
    shareMutex.withLock {
      val closedMac = macId
      if (connectEpoch == owned && closedMac != null) {
        connection = Connection.Closed(closedMac, "userDisconnected", null, false)
      }
    }
  }

  // MARK: - Sharing (§4.3)

  private suspend fun beginShare(target: String, send: suspend (MirrorTransport) -> Unit) {
    val transport = requireTransport()
    // The waiter is registered before the send, in the same critical
    // section that opens the generation: a frame that arrives inside the
    // send still finds its waiter. Admission is the first statement here:
    // a share may start only while the connected epoch is current.
    val deferred = CompletableDeferred<Unit>()
    val generation = shareMutex.withLock {
      if (connectedEpoch == 0 || connectedEpoch != connectEpoch) {
        throw MirrorModuleError("notConnected", "Not connected to this Mac.")
      }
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
      // earlier share are discarded when they arrive. Both handlers enqueue
      // on Dispatchers.Main — never Main.immediate — so they serialize in
      // delivery order behind anything already queued.
      decoder.onFirstFrame = { size -> scope.launch(Dispatchers.Main) { didDrawFirstFrame(size, generation) } }
      decoder.onPictureSizeChanged = { size -> scope.launch(Dispatchers.Main) { didChangePictureSize(size, generation) } }
      generation
    }
    onShareEnded?.invoke()
    // The send owns one right: to fail the waiter of the generation it was
    // launched for. It never cancels the send and never rethrows what the
    // send threw: the waiter carries the outcome. The failure is enqueued
    // on Dispatchers.Main behind any first-frame callback already queued,
    // so the two claims serialize in delivery order. Main.immediate would
    // let a failure that resumes on main overtake a queued callback.
    scope.launch(start = CoroutineStart.UNDISPATCHED) {
      try {
        send(transport)
      } catch (error: CancellationException) {
        throw error
      } catch (error: Throwable) {
        scope.launch(Dispatchers.Main) {
          failShare(generation, MirrorModuleError("timeout", "The Mac did not answer in time.", error))
        }
      }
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
    try {
      transport?.send(MirrorWireKind.SELECT_SOURCE, null)
    } catch (error: CancellationException) {
      throw error
    } catch (error: Exception) {
      // Resolved anyway: the share already ended locally.
    }
  }

  /**
   * One retire routine, always called with the mutex held. Returns the
   * pending waiter; the caller fails it after releasing the mutex. It has
   * exactly three callers: stop, the first step of disconnect, and a send
   * failure that wins its waiter.
   */
  private fun retireShareLocked(): CompletableDeferred<Unit>? {
    shareGeneration += 1
    decoder.onFirstFrame = null
    decoder.onPictureSizeChanged = null
    val pending = pendingShare
    pendingShare = null
    lastFrame = null
    // Under the same mutex: a replacement share cannot slip between the
    // invalidation and the stand-down.
    share = Share.None
    return pending
  }

  /**
   * Drops the waiter, the decoder callbacks, the cached frame and the share
   * state, and tells the view to clear. The transport I/O that follows
   * cannot resurrect them.
   */
  private suspend fun invalidateShare(error: MirrorModuleError) {
    val pending = shareMutex.withLock { retireShareLocked() }
    pending?.completeExceptionally(error)
    onShareEnded?.invoke()
  }

  /**
   * Rejects the waiter only when it is still this generation's, retiring the
   * failed share where it started: the phase goes `starting` → `none`,
   * through the observer. When the waiter is gone or belongs to a newer
   * generation, a replacement keeps its waiter, callbacks and `starting`.
   */
  private suspend fun failShare(generation: Int, error: MirrorModuleError) {
    val pending = shareMutex.withLock {
      if (pendingShareGeneration != generation || pendingShare == null) return@withLock null
      retireShareLocked()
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
    sendDetached(transport, MirrorWireKind.VIEWPORT, payload)
  }

  /** A touch aimed at the Mac, already mapped back through zoom and pan. */
  fun sendInput(payload: ByteArray?) {
    if (connection !is Connection.Connected) return
    sendDetached(transport, MirrorWireKind.INPUT, payload)
  }

  /**
   * Sends one input payload on the current connection and waits until the
   * transport write finished. `connect` flushes a held pointer's release
   * through here on the old connection before the replacement opens, so the
   * send is awaited — not detached.
   */
  suspend fun sendInputAndWait(payload: ByteArray?) {
    val active = transport
    if (active == null || connection !is Connection.Connected) return
    try {
      active.send(MirrorWireKind.INPUT, payload)
    } catch (error: CancellationException) {
      throw error
    } catch (error: Throwable) {
      // Dropped: the share already ended locally.
    }
  }

  /**
   * Best-effort send from a detached coroutine: a failed pointer, scroll or
   * pane send during a stop or disconnect must not end the session scope
   * with an uncaught exception. Cancellation is rethrown.
   */
  private fun sendDetached(transport: MirrorTransport?, kind: MirrorWireKind, payload: ByteArray?) {
    val active = transport ?: return
    scope.launch {
      try {
        active.send(kind, payload)
      } catch (error: CancellationException) {
        throw error
      } catch (error: Throwable) {
        // Dropped: the share already ended locally, and no input send may
        // reach the uncaught-exception handler.
      }
    }
  }
}

/** Rejected promises carry one of these (`code` + a line safe to show). */
class MirrorModuleError(code: String, message: String, cause: Throwable? = null) :
  CodedException(code, message, cause)
