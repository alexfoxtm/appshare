package expo.modules.appsharemirror

import expo.modules.kotlin.exception.CodedException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.util.UUID
import kotlin.coroutines.coroutineContext
import kotlin.time.Duration.Companion.nanoseconds

class MirrorSession(val decoder: MirrorFrameDecoder = UnavailableFrameDecoder()) {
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
    val displays: List<MirrorMirrorGrant.Display> = emptyList(),
    val canControl: Boolean = false,
    val inputPaused: Boolean = false,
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

  var onCapturePointerRelease: (() -> ByteArray?)? = null
  var lastFrame: Triple<Int, MirrorGeometry.Size, ShareTarget>? = null
    private set
  var transport: MirrorTransport? = null

  data class PictureGrant(val owner: Int, val generation: Int, val scope: String)

  private class PendingShare(
    val id: UUID,
    val generation: Int,
    val target: String,
    val request: MirrorViewerModeRequest?,
    val deadline: Long,
    val deferred: CompletableDeferred<Unit>,
    val timeout: Job,
    var sent: Boolean = false,
    var grant: PictureGrant? = null,
  )

  private class PendingRegrant(
    val id: UUID,
    val request: MirrorViewerModeRequest,
    val picture: PictureGrant,
    val deadline: Long,
    val deferred: CompletableDeferred<Unit>,
    val timeout: Job,
    var sent: Boolean = false,
  )

  private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
  private val shareMutex = Mutex()
  private var connectEpoch = 0
  private var closing = false
  private var link: MirrorLink? = null
  private var transportTurn: Deferred<Result<Map<String, String>>>? = null
  private var wireTurn: Job? = null
  private var shareGeneration = 0
  private var frameId = 0
  private var pendingShare: PendingShare? = null
  private var pendingRegrant: PendingRegrant? = null
  @Volatile private var runningPicture: PictureGrant? = null
  private var pictureSequence: Long? = null
  private var windowList: MirrorWindowList? = null
  private var reservedGeneration: String? = null
  private var pane = MirrorGeometry.Size.ZERO
  private var localCursor = true
  private var fps = 60

  suspend fun connect(macId: String, macName: String): Map<String, String> {
    val transport = transport ?: throw error("notConnected")
    val turn = shareMutex.withLock {
      connectEpoch += 1
      closing = false
      val owner = connectEpoch
      retireConnectionLocked(error("cancelled"))
      connection = Connection.Connecting(macId)
      val previous = transportTurn
      scope.async(Dispatchers.Main) {
        previous?.join()
        open(transport, owner, macId, macName)
      }.also { transportTurn = it }
    }
    return withContext(NonCancellable) { turn.await() }.getOrThrow()
  }

  private suspend fun open(
    transport: MirrorTransport, owner: Int, macId: String, macName: String,
  ): Result<Map<String, String>> {
    if (!shareMutex.withLock { connectEpoch == owner }) return Result.failure(error("superseded"))
    val opened = try {
      transport.open(macId, owner,
        onMessage = { inbound ->
          if (inbound.owner == owner) withContext(Dispatchers.Main.immediate) { receive(inbound) }
        },
        onClose = { goodbye ->
          withContext(Dispatchers.Main.immediate) {
            shareMutex.withLock { closeConnectionLocked(owner, "networkLost", goodbye.message) }
          }
          Unit
        },
      )
    } catch (failure: Exception) {
      return shareMutex.withLock {
        if (connectEpoch != owner) {
          Result.failure(error("superseded"))
        } else {
          connectEpoch += 1
          retireConnectionLocked(error("timeout"))
          connection = Connection.Closed(macId, "timeout", null, false)
          Result.failure(failure as? MirrorModuleError ?: error("timeout", failure))
        }
      }
    }
    val published = shareMutex.withLock {
      if (connectEpoch != owner) return@withLock false
      link = opened
      connection = Connection.Connected(macId, macName, "nearby")
      true
    }
    if (!published) {
      closeLink(opened)
      return Result.failure(error("superseded"))
    }
    return Result.success(mapOf("macId" to macId, "macName" to macName))
  }

  suspend fun disconnect(expectedEpoch: Int? = null) = withContext(NonCancellable) {
    val close = shareMutex.withLock { closeConnectionLocked(expectedEpoch, "userDisconnected") }
    close?.join()
    Unit
  }

  suspend fun stopSharing(expectedEpoch: Int? = null) = withContext(NonCancellable) {
    val close = shareMutex.withLock {
      if (pendingShare == null && runningPicture == null) return@withLock null
      closeConnectionLocked(expectedEpoch, "userDisconnected")
    }
    close?.join()
    Unit
  }

  private fun closeConnectionLocked(
    expectedEpoch: Int?,
    reason: String,
    message: String? = null,
    failure: MirrorModuleError = error("cancelled"),
  ): Job? {
    if (closing || (expectedEpoch != null && connectEpoch != expectedEpoch)) return null
    val macId = when (val current = connection) {
      is Connection.Connecting -> current.macId
      is Connection.Connected -> current.macId
      is Connection.Reconnecting -> current.macId
      else -> return null
    }
    connectEpoch += 1
    closing = true
    val owner = connectEpoch
    val close = retireConnectionLocked(failure)
    return scope.launch(Dispatchers.Main) {
      close?.join()
      shareMutex.withLock {
        if (connectEpoch == owner) {
          closing = false
          connection = Connection.Closed(macId, reason, message, false)
        }
      }
    }
  }

  /** Invalidate writes and claim their exact link before any suspension. */
  private fun retireConnectionLocked(failure: MirrorModuleError): Job? {
    val owned = link
    link = null
    wireTurn = null
    windowList = null
    reservedGeneration = null
    val hadPicture = lastFrame != null
    runningPicture = null
    lastFrame = null
    pictureSequence = null
    share = Share.None
    sources = Sources()
    settleShareLocked(failure)
    settleRegrantLocked(failure)
    onCapturePointerRelease?.invoke()
    if (hadPicture) onShareEnded?.invoke()
    return owned?.let { scope.launch(Dispatchers.Main) { closeLink(it) } }
  }

  private suspend fun closeLink(owned: MirrorLink) = withContext(NonCancellable) {
    try {
      owned.close()
    } catch (_: Exception) {
      // The link is retired locally even if its close reports an error.
    }
  }

  private suspend fun receive(inbound: MirrorInbound) {
    if (inbound.kind != MirrorWireKind.WINDOW_LIST) return
    val list = parseMirrorWindowList(inbound.payload)
    val eligibility = list?.let(::mirrorEligibility) ?: MirrorEligibility()
    val modes = list?.viewerModes
    shareMutex.withLock {
      if (connectEpoch != inbound.owner) return
      val hasNegotiatedShare = runningPicture != null || pendingShare?.request != null
      if (eligibility.share == MirrorEligibility.Share.NONE ||
        (hasNegotiatedShare && eligibility.share != MirrorEligibility.Share.VIEWER_MODE)
      ) {
        windowList = null
        reservedGeneration = null
        if (pendingShare != null || runningPicture != null) {
          closeConnectionLocked(inbound.owner, "refused", failure = error("notOffered"))
        } else {
          sources = Sources()
        }
        return
      }
      windowList = list
      if (modes?.generation != reservedGeneration) reservedGeneration = null
      if (modes != null) applyHostStateLocked(modes, inbound.owner)
      if (connectEpoch != inbound.owner) return
      sources = Sources(
        screenOffered = true, displayId = eligibility.displayId, displays = eligibility.displays,
        canControl = eligibility.canControl, inputPaused = eligibility.inputPaused,
        windowOffered = eligibility.windowOffered,
      )
    }
  }

  private fun applyHostStateLocked(modes: MirrorViewerModeState, owner: Int) {
    val mirror = modes.mirror.takeIf { modes.active == "mirror" }
    val pending = pendingShare
    val request = pending?.request
    if (pending != null && request != null && pending.sent &&
      beforeDeadline(pending.deadline) && modes.generation != request.generation
    ) {
      if (mirror != null && matches(mirror, request)) {
        val grant = pending.grant
        if (grant != null && mirror.pictureScope != grant.scope) {
          closeConnectionLocked(owner, "refused", failure = error("notOffered"))
          return
        }
        pending.grant = mirror.pictureScope?.let { PictureGrant(owner, pending.generation, it) }
      } else if (modes.note != null) {
        val picture = runningPicture
        if (mirror != null && (picture == null || mirror.pictureScope != picture.scope)) {
          closeConnectionLocked(owner, "refused", failure = error("notOffered"))
          return
        }
        settleShareLocked(error("notOffered"))
        if (runningPicture == null) share = Share.None
      } else if (pending.grant != null) {
        closeConnectionLocked(owner, "refused", failure = error("notOffered"))
        return
      }
    }
    val regrant = pendingRegrant
    if (regrant != null && regrant.sent && regrant.picture == runningPicture &&
      beforeDeadline(regrant.deadline) && modes.generation != regrant.request.generation
    ) {
      if (mirror != null && mirror.pictureScope == regrant.picture.scope && matches(mirror, regrant.request)) {
        settleRegrantLocked(null)
      } else if (modes.note != null) {
        settleRegrantLocked(error("notOffered"))
      }
    }
    val picture = runningPicture
    if (picture != null && mirror?.pictureScope != picture.scope && pendingShare == null) {
      closeConnectionLocked(owner, "refused", failure = error("notOffered"))
    }
  }

  private fun matches(mirror: MirrorMirrorGrant, request: MirrorViewerModeRequest): Boolean =
    (request.display == null || request.display == mirror.display) &&
      request.control == (mirror.controlScope != null)

  suspend fun shareScreen(displayId: String?, control: Boolean? = null) =
    performShareOperation { id, deferred ->
      if (link == null) throw error("notConnected")
      val list = windowList ?: throw error("notOffered")
      when (mirrorEligibility(list).share) {
        MirrorEligibility.Share.NONE -> throw error("notOffered")
        MirrorEligibility.Share.LEGACY_DESKTOP -> {
          if (displayId != null || control == true) throw error("notOffered")
          beginShareLocked(id, "screen", MirrorWireKind.SELECT_SOURCE, MirrorStreamSource.Desktop.payload(), deferred)
        }
        MirrorEligibility.Share.VIEWER_MODE -> {
          val request = mirrorViewerModeRequest(list, displayId, control ?: false) ?: throw error("notOffered")
          if (reservedGeneration == request.generation) throw error("notOffered")
          val modes = list.viewerModes
          val mirror = modes?.mirror
          val picture = runningPicture
          if (picture != null && modes?.active == "mirror" && mirror?.pictureScope == picture.scope &&
            request.display == mirror.display
          ) {
            if (pendingShare != null || pendingRegrant != null) throw error("notOffered")
            reservedGeneration = request.generation
            beginRegrantLocked(id, request, picture, deferred)
          } else {
            reservedGeneration = request.generation
            beginShareLocked(id, "screen", MirrorWireKind.VIEWER_MODE_REQUEST, request.payload(), deferred, request)
          }
        }
      }
    }

  suspend fun shareWindow(offerId: String, choiceId: String) = shareWindow(MirrorWireKind.WINDOW_PICKER)

  suspend fun shareWindowId(windowId: Int) = shareWindow(MirrorWireKind.SELECT_SOURCE)

  private suspend fun shareWindow(kind: MirrorWireKind) = performShareOperation { id, deferred ->
    if (link == null) throw error("notConnected")
    beginShareLocked(id, "window", kind, null, deferred)
  }

  private suspend fun performShareOperation(admit: (UUID, CompletableDeferred<Unit>) -> Unit) {
    val id = UUID.randomUUID()
    val deferred = CompletableDeferred<Unit>()
    try {
      shareMutex.withLock {
        coroutineContext.ensureActive()
        admit(id, deferred)
      }
      deferred.await()
    } catch (cancelled: CancellationException) {
      withContext(NonCancellable) {
        shareMutex.withLock {
          if (pendingShare?.id == id) {
            closeConnectionLocked(connectEpoch, "userDisconnected")
          } else if (pendingRegrant?.id == id) {
            settleRegrantLocked(error("cancelled"))
          }
        }
      }
      throw cancelled
    }
  }

  private fun beginShareLocked(
    id: UUID, target: String, kind: MirrorWireKind, payload: ByteArray?,
    deferred: CompletableDeferred<Unit>, request: MirrorViewerModeRequest? = null,
  ) {
    settleRegrantLocked(error("superseded"))
    settleShareLocked(error("superseded"))
    shareGeneration += 1
    val owner = connectEpoch
    val deadline = System.nanoTime() + DEADLINE_NANOS
    val timeout = scope.launch(Dispatchers.Main) {
      delay((deadline - System.nanoTime()).nanoseconds)
      withContext(NonCancellable) {
        shareMutex.withLock {
          if (pendingShare?.id == id) {
            closeConnectionLocked(owner, "timeout", failure = error("timeout"))
          }
        }
      }
    }
    pendingShare = PendingShare(id, shareGeneration, target, request, deadline, deferred, timeout)
    if (runningPicture == null) share = Share.Starting(target)
    enqueueWriteLocked(kind, payload, authorize = { committing ->
      val pending = pendingShare
      val current = windowList
      if (pending?.id != id || pending.sent || !beforeDeadline(pending.deadline) ||
        (pending.request != null && pending.request.generation != current?.viewerModes?.generation)
      ) return@enqueueWriteLocked false
      if (kind == MirrorWireKind.SELECT_SOURCE && target == "screen" &&
        current?.let(::mirrorEligibility)?.share != MirrorEligibility.Share.LEGACY_DESKTOP
      ) return@enqueueWriteLocked false
      if (committing) pending.sent = true
      true
    }, onFailure = {
      if (pendingShare?.id == id) closeConnectionLocked(owner, "timeout", failure = error("timeout"))
    })
  }

  private fun beginRegrantLocked(
    id: UUID, request: MirrorViewerModeRequest, picture: PictureGrant, deferred: CompletableDeferred<Unit>,
  ) {
    val deadline = System.nanoTime() + DEADLINE_NANOS
    val timeout = scope.launch(Dispatchers.Main) {
      delay((deadline - System.nanoTime()).nanoseconds)
      shareMutex.withLock {
        if (pendingRegrant?.id == id) settleRegrantLocked(error("timeout"))
      }
    }
    pendingRegrant = PendingRegrant(id, request, picture, deadline, deferred, timeout)
    enqueueWriteLocked(MirrorWireKind.VIEWER_MODE_REQUEST, request.payload(), authorize = { committing ->
      val pending = pendingRegrant
      if (pending?.id != id || pending.sent || pending.picture != runningPicture || !beforeDeadline(pending.deadline) ||
        pending.request.generation != windowList?.viewerModes?.generation
      ) return@enqueueWriteLocked false
      if (committing) pending.sent = true
      true
    })
  }

  private fun settleShareLocked(failure: MirrorModuleError?) {
    val pending = pendingShare ?: return
    pendingShare = null
    pending.timeout.cancel()
    if (failure == null) pending.deferred.complete(Unit) else pending.deferred.completeExceptionally(failure)
  }

  private fun settleRegrantLocked(failure: MirrorModuleError?) {
    val pending = pendingRegrant ?: return
    pendingRegrant = null
    if (!pending.sent && reservedGeneration == pending.request.generation) reservedGeneration = null
    pending.timeout.cancel()
    if (failure == null) pending.deferred.complete(Unit) else pending.deferred.completeExceptionally(failure)
  }

  private fun enqueueWriteLocked(
    kind: MirrorWireKind,
    payload: ByteArray?,
    authorize: (committing: Boolean) -> Boolean,
    onFailure: (() -> Unit)? = null,
  ) {
    val owned = link ?: return
    val owner = connectEpoch
    val previous = wireTurn
    wireTurn = scope.launch(Dispatchers.Main) {
      previous?.join()
      if (!shareMutex.withLock { connectEpoch == owner && link === owned && authorize(false) }) return@launch
      try {
        owned.send(kind, payload) {
          shareMutex.withLock { connectEpoch == owner && link === owned && authorize(true) }
        }
      } catch (failure: Exception) {
        shareMutex.withLock { onFailure?.invoke() }
        if (failure is CancellationException) throw failure
      }
    }
  }

  /** The surface acknowledges the exact owner and grant of a decoded pixel. */
  suspend fun pictureGrant(owner: Int): PictureGrant? = shareMutex.withLock { pictureGrantLocked(owner) }

  private fun pictureGrantLocked(owner: Int): PictureGrant? {
    if (connectEpoch != owner || link == null) return null
    val modes = windowList?.viewerModes ?: return null
    if (modes.active != "mirror") return null
    val scope = modes.mirror?.pictureScope ?: return null
    val pending = pendingShare ?: return runningPicture?.takeIf { it.scope == scope }
    return pending.grant?.takeIf { it.scope == scope && beforeDeadline(pending.deadline) }
  }

  suspend fun surfaceAccepted(grant: PictureGrant, sequence: Long, size: MirrorGeometry.Size) {
    shareMutex.withLock {
      if (pictureGrantLocked(grant.owner) != grant || sequence < 0 ||
        !size.width.isFinite() || !size.height.isFinite() || size.width <= 0 || size.height <= 0
      ) return
      val pending = pendingShare
      if (pending != null) {
        val target = if (pending.target == "window") ShareTarget.WINDOW else ShareTarget.SCREEN
        val id = frameId++
        runningPicture = grant
        pictureSequence = sequence
        lastFrame = Triple(id, size, target)
        share = sharing(target, size)
        settleShareLocked(null)
        scope.launch(Dispatchers.Main) { onFirstFrame?.invoke(id, size, target) }
      } else {
        val last = lastFrame ?: return
        val previous = pictureSequence ?: return
        if (sequence <= previous) return
        pictureSequence = sequence
        if (last.second == size) return
        lastFrame = Triple(last.first, size, last.third)
        share = sharing(last.third, size)
        scope.launch(Dispatchers.Main) { onPictureSizeChanged?.invoke(last.first, size) }
      }
    }
  }

  private fun sharing(target: ShareTarget, size: MirrorGeometry.Size): Share =
    if (target == ShareTarget.WINDOW) Share.SharingWindow("", "", size) else Share.SharingScreen(size)

  fun paneDidChange(pane: MirrorGeometry.Size, fps: Int, localCursor: Boolean) {
    val changed = pane != this.pane || fps != this.fps || localCursor != this.localCursor
    this.pane = pane
    this.fps = fps
    this.localCursor = localCursor
    if (!changed) return
    val picture = runningPicture ?: return
    val message = mirrorViewportMessage(pane, localCursor, fps) ?: return
    val payload = JSONObject()
      .put("width", message.width)
      .put("height", message.height)
      .put("localCursor", message.localCursor)
      .put("fps", message.fps)
      .toString()
      .toByteArray()
    scope.launch(Dispatchers.Main) {
      shareMutex.withLock {
        if (pendingShare != null || runningPicture != picture) return@withLock
        enqueueWriteLocked(MirrorWireKind.VIEWPORT, payload, authorize = { _ ->
          pendingShare == null && pictureGrantLocked(picture.owner) == picture
        })
      }
    }
  }

  // Input remains disabled until the authenticated control and surface scopes are wired.
  fun sendInput(payload: ByteArray?) {}

  private companion object {
    const val DEADLINE_NANOS = 10_000_000_000L

    fun beforeDeadline(deadline: Long): Boolean = deadline - System.nanoTime() > 0

    fun error(code: String, cause: Throwable? = null): MirrorModuleError = MirrorModuleError(
      code,
      when (code) {
        "notConnected" -> "Not connected to this Mac."
        "notOffered" -> "This Mac is not offering that."
        "superseded" -> "A newer request took its place."
        "cancelled" -> "Cancelled."
        else -> "The Mac did not answer in time."
      },
      cause,
    )
  }
}

/** Rejected promises carry a code and a line safe to show. */
class MirrorModuleError(code: String, message: String, cause: Throwable? = null) :
  CodedException(code, message, cause)
