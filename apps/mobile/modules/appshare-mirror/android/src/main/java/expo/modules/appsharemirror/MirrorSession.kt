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

class MirrorSession internal constructor(
  val decoder: MirrorFrameDecoder,
  private val nanoTime: () -> Long,
) {
  @JvmOverloads
  constructor(decoder: MirrorFrameDecoder = UnavailableFrameDecoder()) : this(decoder, System::nanoTime)

  sealed interface Connection {
    data object Idle : Connection
    sealed interface Live : Connection {
      val macId: String
    }
    data class Connecting(override val macId: String) : Live
    data class Connected(override val macId: String, val macName: String, val route: String) : Live
    data class Reconnecting(override val macId: String, val attempt: Int) : Live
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
    val macApproval: Boolean = false,
  )

  private var connectionState: Connection = Connection.Idle
  var connection: Connection
    get() = connectionState
    private set(value) {
      if (value != connectionState) {
        connectionState = value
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
  internal var homeTransport: MirrorHomeTransport? = null

  data class PictureGrant(
    val owner: Int, val generation: Int, val scope: String,
    val window: MirrorSingleWindow.Granted? = null,
  )

  internal data class PictureAccess(
    val ingress: PictureGrant?,
    val display: PictureGrant?,
    val ingressGeneration: Long = 0,
    val displayGeneration: Long = 0,
    val ingressDeadline: Long? = null,
  )

  @Volatile private var windowFocus: MirrorModuleLifetime.RouteFocus? = null
  @Volatile private var publishedAccess = PictureAccess(null, null)
  internal val pictureAccess: PictureAccess
    get() {
      val access = publishedAccess
      val focus = windowFocus
      val windowRevoked = access.ingress?.window != null &&
        (focus == null || !focus.foreground.ownsFocus(focus) ||
          access.ingressDeadline?.let { !beforeDeadline(it) } == true)
      if (revokedEpoch == connectEpoch || windowRevoked) return access.copy(ingress = null, display = null)
      return access
    }
  internal var pictureBinding: MirrorPictureBinding? = null
    private set

  internal fun installPictureBinding(binding: MirrorPictureBinding) {
    check(pictureBinding == null)
    pictureBinding = binding
  }

  private data class RouteShare(val owner: String, val focus: MirrorModuleLifetime.RouteFocus)

  private class PendingShare(
    val id: UUID,
    val generation: Int,
    val request: MirrorViewerModeRequest,
    val deadline: Long,
    val deferred: CompletableDeferred<Unit>,
    val timeout: Job,
    val focus: MirrorModuleLifetime.RouteFocus?,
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
    val focus: MirrorModuleLifetime.RouteFocus?,
    var sent: Boolean = false,
  )

  private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
  private val shareMutex = Mutex()
  private val pictureIngressLock = Any()
  @Volatile private var connectEpoch = 0
  private data class RouteReservation(
    val token: String, val macId: String, val revision: String?, val foreground: MirrorModuleLifetime.Foreground,
  )
  private var routeSequence = 0L
  private var pendingRoute: RouteReservation? = null
  private var routeOwner: String? = null
  private var foreground: MirrorModuleLifetime.Foreground? = null
  private var closing = false
  private var link: MirrorLink? = null
  private var transportTurn: Deferred<Result<Map<String, String>>>? = null
  private var pendingHome: MirrorHomeOpen? = null
  private var wireTurn: Job? = null
  private var shareGeneration = 0
  private var frameId = 0
  private var pendingShare: PendingShare? = null
  private var pendingRegrant: PendingRegrant? = null
  private var runningPicture: PictureGrant? = null
  private var readyPresentation: MirrorPresentation? = null
  private var pictureSequence: Long? = null
  private var windowList: MirrorWindowList? = null
  private var offerDeadline: Long? = null
  private var offerAlarm: Job? = null
  private var unwatchOwner: (() -> Unit)? = null
  @Volatile private var revokedEpoch: Int? = null
  private var reservedGeneration: String? = null
  private var desiredViewport: MirrorViewportMessage? = null
  private var committedViewport: MirrorViewportMessage? = null

  internal val ownerToken: String?
    get() = if (closing || revokedEpoch == connectEpoch || foreground?.isCurrent == false || connection !is Connection.Live) {
      null
    } else {
      routeOwner ?: "legacy-$connectEpoch"
    }

  suspend fun connect(macId: String, macName: String): Map<String, String> = connect(macId, macName, null)

  internal suspend fun connect(
    macId: String, macName: String, admitted: MirrorModuleLifetime.Foreground?,
  ): Map<String, String> = connect(macId, macName, admitted, null)

  internal suspend fun prepareRoute(macId: String, admitted: MirrorModuleLifetime.Foreground, revision: String? = null): String =
    shareMutex.withLock {
      coroutineContext.ensureActive()
      if (homeTransport == null || (homeTransport?.requiresRevision == true && revision == null)) throw error("notConnected")
      if (!admitted.isCurrent || routeSequence == Long.MAX_VALUE) throw error("cancelled")
      val token = "route-${++routeSequence}"
      pendingRoute = RouteReservation(token, macId, revision, admitted)
      token
    }

  internal suspend fun connectRoute(
    macId: String, attempt: String, admitted: MirrorModuleLifetime.Foreground,
  ): Map<String, String> = connect(macId, macId, admitted, attempt)

  private suspend fun connect(
    macId: String, macName: String, admitted: MirrorModuleLifetime.Foreground?, routeAttempt: String?,
  ): Map<String, String> {
    val home = homeTransport
    val transport = transport
    if (home == null && (transport == null || routeAttempt != null)) throw error("notConnected")
    val (owner, turn) = shareMutex.withLock {
      coroutineContext.ensureActive()
      if (admitted?.isCurrent == false) throw error("cancelled")
      val revision = if (routeAttempt != null) pendingRoute?.revision else null
      if (home?.requiresRevision == true && revision == null) throw error("notConnected")
      val connectionForeground = if (routeAttempt == null) admitted else {
        val reservation = pendingRoute
        if (reservation == null || reservation.token != routeAttempt ||
          reservation.macId != macId || reservation.foreground !== admitted
        ) {
          throw error("cancelled")
        }
        pendingRoute = null
        if (foreground?.isCurrent == false) closeConnectionLocked(null, "userDisconnected")
        if (!closing && connection is Connection.Live) throw error("superseded")
        reservation.foreground
      }
      advanceConnectEpoch()
      closing = false
      val owner = connectEpoch
      retireConnectionLocked(error("cancelled"))
      foreground = connectionForeground
      routeOwner = routeAttempt
      val opening = Connection.Connecting(macId)
      if (connection == opening) onConnection?.invoke(opening) else connection = opening
      val previous = transportTurn
      val isCurrent = connectionOwner(owner, connectionForeground)
      val prepared = try {
        home?.capture(macId, revision, owner, isCurrent)?.also { open ->
          unwatchOwner = open.ticket.observeRevocation {
            synchronized(pictureIngressLock) {
              if (connectEpoch == owner) revokedEpoch = owner
            }
            scope.launch(Dispatchers.Main) {
              shareMutex.withLock { closeConnectionLocked(owner, "refused") }
            }
          }
        }
      } catch (failure: MirrorModuleError) {
        failOpenLocked(macId, failure)
        throw failure
      }
      pendingHome = prepared
      owner to scope.async(Dispatchers.Main) {
        if (prepared == null) previous?.join()
        open(transport, prepared, owner, macId, macName, isCurrent)
      }.also { transportTurn = it }
    }
    if (home == null) return withContext(NonCancellable) { turn.await() }.getOrThrow()
    return try {
      turn.await().getOrThrow()
    } catch (failure: CancellationException) {
      withContext(NonCancellable) {
        shareMutex.withLock { closeConnectionLocked(owner, "userDisconnected") }
      }
      coroutineContext.ensureActive()
      throw error("cancelled")
    }
  }

  private fun connectionOwner(owner: Int, admitted: MirrorModuleLifetime.Foreground?): () -> Boolean =
    { connectEpoch == owner && revokedEpoch != owner && admitted?.isCurrent != false }

  private suspend fun open(
    transport: MirrorTransport?, home: MirrorHomeOpen?, owner: Int, macId: String, macName: String,
    isCurrent: () -> Boolean,
  ): Result<Map<String, String>> {
    val opened = try {
      if (!isCurrent()) throw error("cancelled")
      val onMessage: suspend (MirrorInbound) -> Unit = { inbound ->
        if (inbound.owner == owner && isCurrent()) withContext(Dispatchers.Main.immediate) { receive(inbound, home != null) }
      }
      val onClose: suspend (MirrorGoodbye) -> Unit = { goodbye ->
        withContext(Dispatchers.Main.immediate) {
          shareMutex.withLock {
            if (isCurrent()) {
              if (goodbye.removed) home?.ticket?.removed()
              closeConnectionLocked(owner, if (goodbye.removed && home != null) "refused" else "networkLost",
                if (home == null) goodbye.message else null)
            }
          }
        }
      }
      if (home != null) home.open(onMessage, onClose)
      else checkNotNull(transport).open(macId, owner, onMessage, onClose)
    } catch (failure: Exception) {
      return withContext(NonCancellable) {
        shareMutex.withLock {
          if (connectEpoch != owner) {
            Result.failure(error("superseded"))
          } else {
            val reason = failure as? MirrorModuleError ?: error("timeout", failure)
            failOpenLocked(macId, reason)
            Result.failure(reason)
          }
        }
      }
    }
    return withContext(NonCancellable) {
      val failure = shareMutex.withLock {
        if (connectEpoch != owner || revokedEpoch == owner) return@withLock error("superseded")
        val connected = Connection.Connected(macId, macName, "nearby")
        val publish = {
          pendingHome = null
          link = opened
          connectionState = connected
          true
        }
        val current = foreground?.submitIfCurrent(submit = publish) ?: publish()
        if (!current) {
          if (routeOwner == null) return@withLock error("superseded")
          val revoked = error("cancelled")
          failOpenLocked(macId, revoked)
          return@withLock revoked
        }
        // Observers may acquire the module lifetime lock, so notify after releasing the foreground lock.
        if (home != null && windowList == null) armFirstOfferLocked(owner)
        onConnection?.invoke(connected)
        // A selected Home route withholds its pre-open catalog, so admission is
        // the one publication: screen and window eligibility decided together.
        if (routeOwner != null) {
          if (windowList != null) publishSourcesLocked()
        } else if (windowList?.singleWindow == MirrorSingleWindow.Offered) {
          publishSourcesLocked()
        }
        null
      }
      if (failure != null) {
        closeLink(opened)
        Result.failure(failure)
      } else {
        Result.success(mapOf("macId" to macId, "macName" to macName))
      }
    }
  }

  private fun failOpenLocked(macId: String, failure: MirrorModuleError) {
    pendingHome?.cancel()
    pendingHome = null
    advanceConnectEpoch()
    retireConnectionLocked(failure)
    val reason = when (failure.code) {
      "homeRouteUnavailable", "homeRouteAmbiguous", "homeRouteAuthenticationUnavailable" -> "refused"
      "cancelled" -> "userDisconnected"
      else -> "timeout"
    }
    connection = Connection.Closed(macId, reason, failure.message.takeUnless { reason == "timeout" }, false)
  }

  internal suspend fun disconnectForeground(retired: MirrorModuleLifetime.Foreground) {
    shareMutex.withLock {
      if (pendingRoute?.foreground === retired) pendingRoute = null
      if (foreground === retired) closeConnectionLocked(null, "userDisconnected")
    }
  }

  internal suspend fun releaseRoute(attempt: String) = withContext(NonCancellable) {
    val close = shareMutex.withLock {
      if (pendingRoute?.token == attempt) pendingRoute = null
      if (routeOwner == attempt) closeConnectionLocked(connectEpoch, "userDisconnected") else null
    }
    close?.join()
    Unit
  }

  internal suspend fun disconnectRoute(owner: String) = withContext(NonCancellable) {
    val close = shareMutex.withLock {
      if (ownerToken == owner) closeConnectionLocked(connectEpoch, "userDisconnected") else null
    }
    close?.join()
    Unit
  }

  internal suspend fun stopSharingRoute(owner: String) = stopSharing(null, owner)

  suspend fun disconnect(expectedEpoch: Int? = null) = withContext(NonCancellable) {
    val close = shareMutex.withLock { closeConnectionLocked(expectedEpoch, "userDisconnected") }
    close?.join()
    Unit
  }

  suspend fun stopSharing(expectedEpoch: Int? = null) = stopSharing(expectedEpoch, null)

  private suspend fun stopSharing(expectedEpoch: Int?, expectedOwner: String?) = withContext(NonCancellable) {
    val close = shareMutex.withLock {
      if (expectedOwner != null && ownerToken != expectedOwner) return@withLock null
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
    val macId = (connection as? Connection.Live)?.macId ?: return null
    advanceConnectEpoch()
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
    clearFirstOfferLocked()
    unwatchOwner?.invoke()
    unwatchOwner = null
    pendingHome?.let {
      it.cancel()
      transportTurn?.cancel()
      pendingHome = null
    }
    foreground = null
    val owned = link
    link = null
    wireTurn = null
    windowList = null
    reservedGeneration = null
    val hadPicture = lastFrame != null
    runningPicture = null
    windowFocus = null
    readyPresentation = null
    publishPictureLocked()
    lastFrame = null
    pictureSequence = null
    committedViewport = null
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

  private fun clearFirstOfferLocked() {
    offerAlarm?.cancel()
    offerAlarm = null
    offerDeadline = null
  }

  private fun armFirstOfferLocked(owner: Int) {
    val deadline = nanoTime() + 3_000_000_000L
    offerDeadline = deadline
    offerAlarm = scope.launch(Dispatchers.Main) {
      while (true) {
        val remaining = deadline - nanoTime()
        if (remaining > 0) delay(remaining.nanoseconds)
        shareMutex.withLock {
          if (owner != connectEpoch || offerDeadline != deadline || closing ||
            foreground?.isCurrent == false || connection !is Connection.Live) return@launch
          if (!beforeDeadline(deadline)) {
            closeConnectionLocked(owner, "refused", failure = error("notOffered"))
            return@launch
          }
        }
      }
    }
  }

  private suspend fun receive(inbound: MirrorInbound, home: Boolean) {
    if (inbound.kind != MirrorWireKind.WINDOW_LIST) return
    val list = parseMirrorWindowList(inbound.payload)
    val eligibility = list?.let(::mirrorEligibility) ?: MirrorEligibility()
    val modes = list?.viewerModes
    shareMutex.withLock {
      if (connectEpoch != inbound.owner || foreground?.isCurrent == false) return
      if (revokedEpoch == inbound.owner) return
      if (home && modes?.mirror?.controlScope != null && (pendingShare != null || runningPicture != null)) {
        closeConnectionLocked(inbound.owner, "refused", failure = error("notOffered"))
        return
      }
      if (home && offerDeadline?.let { !beforeDeadline(it) } == true) {
        closeConnectionLocked(inbound.owner, "refused", failure = error("notOffered"))
        return
      }
      val single = list?.singleWindow
      if (windowFocus != null || single is MirrorSingleWindow.Pending || single is MirrorSingleWindow.Granted) {
        if (list == null || !acceptWindowStateLocked(list, inbound.owner)) {
          closeConnectionLocked(inbound.owner, "refused", failure = error("notOffered"))
          return
        }
        windowList = list
        publishPictureLocked()
        return
      }
      val windowOffer = home && routeOwner != null && single == MirrorSingleWindow.Offered
      if (modes == null || (!windowOffer && eligibility.share != MirrorEligibility.Share.VIEWER_MODE)) {
        if (home) {
          if (windowList == null && pendingShare == null && runningPicture == null &&
            list?.isPreOfferWaitingList == true) return
          closeConnectionLocked(inbound.owner, "refused", failure = error("notOffered"))
          return
        }
        windowList = null
        reservedGeneration = null
        if (pendingShare != null || runningPicture != null) {
          closeConnectionLocked(inbound.owner, "refused", failure = error("notOffered"))
        } else {
          sources = Sources()
        }
        return
      }
      // Before open returns, a selected Home route keeps the first catalog but
      // publishes nothing: Sources must carry the final approval state once.
      if (home && routeOwner != null && link == null) {
        val next = list ?: return
        val held = windowList
        if (held == null) {
          windowList = next
        } else if (!sameHomeOffer(held, next)) {
          closeConnectionLocked(inbound.owner, "refused", failure = error("notOffered"))
        }
        return
      }
      if (home) clearFirstOfferLocked()
      windowList = list
      if (modes.generation != reservedGeneration) reservedGeneration = null
      applyHostStateLocked(modes, inbound.owner)
      publishPictureLocked()
      if (connectEpoch != inbound.owner) return
      publishSourcesLocked(eligibility)
    }
  }

  /** One launch, offer generation, target set and window state: a repeat, never a substitute. */
  private fun sameHomeOffer(held: MirrorWindowList, next: MirrorWindowList): Boolean {
    if (held.launchID != next.launchID) return false
    val heldModes = held.viewerModes ?: return false
    val nextModes = next.viewerModes ?: return false
    return heldModes.generation == nextModes.generation &&
      heldModes.offered.toSet() == nextModes.offered.toSet() &&
      held.singleWindow == next.singleWindow
  }

  private fun canRequestWindowLocked(list: MirrorWindowList): Boolean =
    list.singleWindow == MirrorSingleWindow.Offered && routeOwner != null && ownerToken != null &&
      link != null && connection is Connection.Connected && pictureBinding != null &&
      pendingShare == null && runningPicture == null && pendingRegrant == null &&
      reservedGeneration != list.viewerModes?.generation

  private fun publishSourcesLocked(current: MirrorEligibility? = null) {
    val list = windowList ?: return
    val eligibility = current ?: mirrorEligibility(list)
    sources = Sources(
      screenOffered = eligibility.share == MirrorEligibility.Share.VIEWER_MODE,
      displayId = eligibility.displayId, displays = eligibility.displays,
      canControl = homeTransport == null && eligibility.canControl, inputPaused = eligibility.inputPaused,
      macApproval = canRequestWindowLocked(list),
    )
  }

  private fun acceptWindowStateLocked(list: MirrorWindowList, owner: Int): Boolean {
    val focus = windowFocus ?: return false
    if (!focus.isCurrent || ownerToken == null || list.launchID != windowList?.launchID) return false
    val next = list.singleWindow
    val pending = pendingShare
    val bound = pending?.grant ?: runningPicture
    if (pending != null && (!pending.sent || !beforeDeadline(pending.deadline))) return false
    if (bound != null) return next is MirrorSingleWindow.Granted && bound.window == next
    if (pending == null || pending.focus !== focus) return false
    val request = pending.request.generation
    return when (next) {
      is MirrorSingleWindow.Pending -> next.request == request
      is MirrorSingleWindow.Granted -> {
        if (next.request != request || windowList?.singleWindow != MirrorSingleWindow.Pending(request)) return false
        pending.grant = PictureGrant(owner, pending.generation, next.pictureScope, next)
        true
      }
      else -> false
    }
  }

  private fun applyHostStateLocked(modes: MirrorViewerModeState, owner: Int) {
    val mirror = modes.mirror.takeIf { modes.active == "mirror" }
    val pending = pendingShare
    if (pending != null && pending.sent &&
      beforeDeadline(pending.deadline) && modes.generation != pending.request.generation
    ) {
      if (mirror != null && matches(mirror, pending.request)) {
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
        if (runningPicture == null) {
          share = Share.None
        } else {
          enqueueViewportLocked(replay = true)
        }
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

  suspend fun shareScreen(displayId: String?, control: Boolean? = null) = shareScreen(displayId, control, null)

  internal suspend fun shareScreenRoute(owner: String, focus: MirrorModuleLifetime.RouteFocus, displayId: String?) =
    shareScreen(displayId, null, RouteShare(owner, focus))

  internal suspend fun shareMacWindowRoute(owner: String, focus: MirrorModuleLifetime.RouteFocus) =
    performShareOperation { id, deferred ->
      val route = RouteShare(owner, focus)
      requireRouteShareLocked(route)
      val list = windowList?.takeIf(::canRequestWindowLocked) ?: throw error("notOffered")
      val generation = list.viewerModes?.generation ?: throw error("notOffered")
      val request = MirrorViewerModeRequest(generation, "windows", null, null)
      reservedGeneration = generation
      windowFocus = focus
      beginShareLocked(id, request, deferred, focus.foreground, route)
    }

  internal suspend fun rejectWindowShareRoute(owner: String, focus: MirrorModuleLifetime.RouteFocus): Unit =
    shareMutex.withLock {
      requireRouteShareLocked(RouteShare(owner, focus))
      throw error("notOffered")
    }

  private fun requireRouteShareLocked(route: RouteShare) {
    if (!route.focus.isCurrent) throw error("cancelled")
    if (ownerToken != route.owner || foreground !== route.focus.foreground ||
      (connection as? Connection.Connected)?.macId != route.focus.macId
    ) throw error("superseded")
  }

  private suspend fun shareScreen(displayId: String?, control: Boolean?, route: RouteShare?) =
    performShareOperation { id, deferred ->
      if (windowFocus != null) throw error("notOffered")
      route?.let {
        requireRouteShareLocked(it)
        settleRevokedRouteFocusLocked(pendingShare?.focus)
        settleRevokedRouteFocusLocked(pendingRegrant?.focus)
      }
      if (link == null) throw error("notConnected")
      val list = windowList?.takeIf { mirrorEligibility(it).share == MirrorEligibility.Share.VIEWER_MODE }
        ?: throw error("notOffered")
      val selectedHome = homeTransport?.requiresRevision == true
      if (selectedHome && (route == null || (runningPicture == null && displayId != null))) throw error("notOffered")
      val selection = mirrorViewerModeRequest(list, displayId, homeTransport == null && control == true)
        ?: throw error("notOffered")
      val request = if (selectedHome && runningPicture == null) selection.copy(display = null) else selection
      if (reservedGeneration == request.generation) throw error("notOffered")
      val admitted = foreground?.takeIf { request.control == false }
      val modes = list.viewerModes
      val mirror = modes?.mirror
      val picture = runningPicture
      if (picture != null && modes?.active == "mirror" && mirror?.pictureScope == picture.scope &&
        request.display == mirror.display
      ) {
        if (pendingShare != null || pendingRegrant != null) throw error("notOffered")
        reservedGeneration = request.generation
        beginRegrantLocked(id, request, picture, deferred, admitted, route)
      } else {
        reservedGeneration = request.generation
        beginShareLocked(id, request, deferred, admitted, route)
      }
    }

  suspend fun shareWindow(offerId: String, choiceId: String) {
    throw error("notOffered")
  }

  suspend fun shareWindowId(windowId: Int) {
    throw error("notOffered")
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

  internal suspend fun retireRouteFocus(focus: MirrorModuleLifetime.RouteFocus) {
    shareMutex.withLock { retireRouteFocusLocked(focus) }
  }

  private fun retireRouteFocusLocked(focus: MirrorModuleLifetime.RouteFocus) {
    if (windowFocus === focus) {
      closeConnectionLocked(connectEpoch, "userDisconnected")
      return
    }
    val pending = pendingShare
    if (pending != null && pending.focus === focus && !pending.sent) {
      if (reservedGeneration == pending.request.generation) reservedGeneration = null
      settleShareLocked(error("cancelled"))
      publishPictureLocked()
      if (runningPicture == null) share = Share.None else enqueueViewportLocked(replay = true)
      if (windowList?.singleWindow == MirrorSingleWindow.Offered) publishSourcesLocked()
    }
    val regrant = pendingRegrant
    if (regrant != null && regrant.focus === focus && !regrant.sent) settleRegrantLocked(error("cancelled"))
  }

  // Blur can precede its Main cleanup, including when a writer rejects admission or a timer wakes.
  private fun settleRevokedRouteFocusLocked(focus: MirrorModuleLifetime.RouteFocus?) {
    if (focus != null && focus.foreground.isCurrent && !focus.isCurrent) retireRouteFocusLocked(focus)
  }

  private fun beginShareLocked(
    id: UUID, request: MirrorViewerModeRequest, deferred: CompletableDeferred<Unit>,
    admitted: MirrorModuleLifetime.Foreground?, route: RouteShare?,
  ) {
    settleRegrantLocked(error("superseded"))
    settleShareLocked(error("superseded"))
    shareGeneration += 1
    val owner = connectEpoch
    val window = request.mode == "windows"
    val deadline = nanoTime() + (if (window) WINDOW_DEADLINE_NANOS else DEADLINE_NANOS)
    val timeout = scope.launch(Dispatchers.Main) {
      delay((deadline - nanoTime()).nanoseconds)
      withContext(NonCancellable) {
        shareMutex.withLock {
          settleRevokedRouteFocusLocked(route?.focus)
          if (pendingShare?.id == id) {
            closeConnectionLocked(owner, "timeout", failure = error("timeout"))
          }
        }
      }
    }
    pendingShare = PendingShare(id, shareGeneration, request, deadline, deferred, timeout, route?.focus)
    publishPictureLocked()
    if (runningPicture == null) share = Share.Starting(if (window) "window" else "screen")
    if (window) sources = Sources() else if (sources.macApproval) sources = sources.copy(macApproval = false)
    enqueueWriteLocked(MirrorWireKind.VIEWER_MODE_REQUEST, request.payload(), admitted, route, authorize = { committing ->
      val pending = pendingShare
      if (pending?.id != id || pending.sent || !beforeDeadline(pending.deadline) ||
        pending.request.generation != windowList?.viewerModes?.generation
      ) return@enqueueWriteLocked false
      if (committing) pending.sent = true
      true
    }, onFailure = {
      settleRevokedRouteFocusLocked(route?.focus)
      if (pendingShare?.id == id) closeConnectionLocked(owner, "timeout", failure = error("timeout"))
    })
  }

  private fun beginRegrantLocked(
    id: UUID, request: MirrorViewerModeRequest, picture: PictureGrant, deferred: CompletableDeferred<Unit>,
    admitted: MirrorModuleLifetime.Foreground?, route: RouteShare?,
  ) {
    val deadline = nanoTime() + DEADLINE_NANOS
    val timeout = scope.launch(Dispatchers.Main) {
      delay((deadline - nanoTime()).nanoseconds)
      shareMutex.withLock {
        settleRevokedRouteFocusLocked(route?.focus)
        if (pendingRegrant?.id == id) settleRegrantLocked(error("timeout"))
      }
    }
    pendingRegrant = PendingRegrant(id, request, picture, deadline, deferred, timeout, route?.focus)
    enqueueWriteLocked(MirrorWireKind.VIEWER_MODE_REQUEST, request.payload(), admitted, route, authorize = { committing ->
      val pending = pendingRegrant
      if (pending?.id != id || pending.sent || pending.picture != runningPicture || !beforeDeadline(pending.deadline) ||
        pending.request.generation != windowList?.viewerModes?.generation
      ) return@enqueueWriteLocked false
      if (committing) pending.sent = true
      true
    }, onFailure = { settleRevokedRouteFocusLocked(route?.focus) })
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
    admitted: MirrorModuleLifetime.Foreground? = null,
    route: RouteShare? = null,
    authorize: (committing: Boolean) -> Boolean,
    onFailure: (() -> Unit)? = null,
  ) {
    val owned = link ?: return
    val owner = connectEpoch
    val previous = wireTurn
    fun authorizeWrite(committing: Boolean): Boolean {
      if (connectEpoch != owner || link !== owned) return false
      if (route != null) {
        if (ownerToken != route.owner || foreground !== route.focus.foreground) return false
        return route.focus.foreground.submitIfCurrent(route.focus) { authorize(committing) }
      }
      if (admitted == null) return authorize(committing)
      return foreground === admitted && admitted.submitIfCurrent { authorize(committing) }
    }
    wireTurn = scope.launch(Dispatchers.Main) {
      previous?.join()
      val ready = shareMutex.withLock {
        authorizeWrite(false).also { if (!it) settleRevokedRouteFocusLocked(route?.focus) }
      }
      if (!ready) return@launch
      try {
        owned.send(kind, payload) {
          shareMutex.withLock {
            // Commit against exact focus and foreground revocation here. The writer performs
            // blocking socket I/O after this callback releases both locks.
            authorizeWrite(true).also { if (!it) settleRevokedRouteFocusLocked(route?.focus) }
          }
        }
      } catch (failure: Exception) {
        shareMutex.withLock { onFailure?.invoke() }
        if (failure is CancellationException) throw failure
      }
    }
  }

  /** The surface acknowledges the exact owner and grant of a decoded pixel. */
  suspend fun pictureGrant(owner: Int): PictureGrant? = shareMutex.withLock { pictureGrantLocked(owner) }

  internal suspend fun capturePictureIngress(owner: Int): MirrorPictureIngress? = shareMutex.withLock {
    val grant = pictureGrantLocked(owner) ?: return@withLock null
    val generation = pictureAccess.ingressGeneration
    val admitted = foreground
    val focus = windowFocus
    MirrorPictureIngress(grant) { submit ->
      // Connection and picture publication share this fence. The captured foreground fences
      // lifecycle revocation independently of Main and of the session teardown coroutine.
      synchronized(pictureIngressLock) {
        val access = pictureAccess
        if (revokedEpoch == owner || connectEpoch != owner || access.ingress != grant || access.ingressGeneration != generation) {
          false
        } else {
          val submitBeforeDeadline = {
            val deadline = access.ingressDeadline
            (deadline == null || beforeDeadline(deadline)) && submit()
          }
          admitted?.submitIfCurrent(focus, submitBeforeDeadline) ?: submitBeforeDeadline()
        }
      }
    }
  }

  private fun advanceConnectEpoch() {
    routeOwner = null
    synchronized(pictureIngressLock) { connectEpoch += 1 }
  }

  private fun pictureGrantLocked(owner: Int, checkDeadline: Boolean = true): PictureGrant? {
    if (revokedEpoch == owner || connectEpoch != owner || link == null || foreground?.isCurrent == false) return null
    val modes = windowList?.viewerModes ?: return null
    val focus = windowFocus
    if (focus != null) {
      if (!focus.isCurrent) return null
      val approved = windowList?.singleWindow as? MirrorSingleWindow.Granted ?: return null
      val pending = pendingShare
      if (pending != null && checkDeadline && !beforeDeadline(pending.deadline)) return null
      return (pending?.grant ?: runningPicture)?.takeIf { it.window == approved }
    }
    if (modes.active != "mirror") return null
    val scope = modes.mirror?.pictureScope ?: return null
    val pending = pendingShare ?: return runningPicture?.takeIf { it.scope == scope }
    return pending.grant?.takeIf { it.scope == scope && (!checkDeadline || beforeDeadline(pending.deadline)) }
  }

  private fun publishPictureLocked() {
    val ingress = pictureGrantLocked(connectEpoch, checkDeadline = false)
    // Settlement removes the deadline without retiring admissions for the same grant.
    val ingressDeadline = if (ingress != null) pendingShare?.deadline else null
    val modes = windowList?.viewerModes
    // An ungranted switch pauses ingress while the host still owns the old
    // picture. A changed scope (or an accepted new grant) revokes those pixels.
    val display = runningPicture?.takeIf {
      if (it.window != null) ingress == it
      else link != null && modes?.active == "mirror" && modes.mirror?.pictureScope == it.scope &&
        (ingress == null || ingress == it)
    }
    val previous = publishedAccess
    val ingressChanged = previous.ingress != ingress
    val displayChanged = previous.display != display
    if (!ingressChanged && !displayChanged && previous.ingressDeadline == ingressDeadline) return
    if (displayChanged) readyPresentation = null
    // Publish the fences under the session lock before any main-thread reconciliation.
    synchronized(pictureIngressLock) {
      publishedAccess = PictureAccess(
        ingress, display,
        previous.ingressGeneration + if (ingressChanged) 1 else 0,
        previous.displayGeneration + if (displayChanged) 1 else 0,
        ingressDeadline,
      )
    }
    val binding = pictureBinding ?: return
    if (Dispatchers.Main.immediate.isDispatchNeeded(scope.coroutineContext)) {
      scope.launch { binding.reconcile() }
    } else {
      binding.reconcile()
    }
  }

  internal fun acceptRendered(
    grant: PictureGrant, presentation: MirrorPresentation, sequence: Long, render: MirrorRendered,
  ) {
    scope.launch(Dispatchers.Main) {
      surfaceAccepted(grant, sequence, render.size, presentation) {
        render.ingressGeneration == pictureAccess.ingressGeneration && render.isCurrent()
      }
    }
  }

  internal fun requestPictureKeyframe(grant: PictureGrant, presentation: MirrorPresentation) {
    scope.launch(Dispatchers.Main) {
      shareMutex.withLock {
        enqueueWriteLocked(MirrorWireKind.KEYFRAME_REQUEST, null, authorize = {
          pictureGrantLocked(grant.owner) == grant && pictureBinding?.presentation === presentation
        })
      }
    }
  }

  internal fun failPicture(grant: PictureGrant, presentation: MirrorPresentation) {
    scope.launch(Dispatchers.Main) {
      shareMutex.withLock {
        if (pictureGrantLocked(grant.owner) == grant && pictureBinding?.presentation === presentation) {
          val message = "The picture decoder stopped."
          closeConnectionLocked(grant.owner, "refused", message, MirrorModuleError("noPicture", message))
        }
      }
    }
  }

  suspend fun surfaceAccepted(grant: PictureGrant, sequence: Long, size: MirrorGeometry.Size) =
    surfaceAccepted(grant, sequence, size, null) { true }

  private suspend fun surfaceAccepted(
    grant: PictureGrant,
    sequence: Long,
    size: MirrorGeometry.Size,
    presentation: MirrorPresentation?,
    isRenderCurrent: () -> Boolean,
  ) {
    shareMutex.withLock {
      val binding = pictureBinding
      if ((binding != null && presentation == null) || binding?.presentation !== presentation ||
        sequence < 0 || !size.width.isFinite() || !size.height.isFinite() || size.width <= 0 || size.height <= 0 ||
        !isRenderCurrent() || pictureGrantLocked(grant.owner) != grant
      ) return
      if (pendingShare != null) {
        val window = grant.window?.let { approved ->
          windowList?.windows?.singleOrNull()?.takeIf { it.id == approved.windowId } ?: return
        }
        val target = if (window == null) ShareTarget.SCREEN else ShareTarget.WINDOW
        val id = frameId++
        runningPicture = grant
        pictureSequence = sequence
        lastFrame = Triple(id, size, target)
        share = if (window == null) Share.SharingScreen(size)
        else Share.SharingWindow(window.appName, window.title, size)
        settleShareLocked(null)
        publishPictureLocked()
        readyPresentation = presentation
        enqueueViewportLocked(replay = true)
        deliverPictureLocked(grant, presentation, id, MirrorPictureNotice.Kind.FIRST, size, target)
      } else {
        val last = lastFrame ?: return
        val previous = pictureSequence ?: return
        if (sequence <= previous) return
        pictureSequence = sequence
        val rehost = presentation !== readyPresentation
        readyPresentation = presentation
        if (last.second != size) {
          lastFrame = Triple(last.first, size, last.third)
          share = (share as? Share.SharingWindow)?.copy(picture = size) ?: Share.SharingScreen(size)
        } else if (!rehost) {
          return
        }
        val kind = if (rehost) MirrorPictureNotice.Kind.REHOST else MirrorPictureNotice.Kind.RESIZE
        deliverPictureLocked(grant, presentation, last.first, kind, size, last.third)
      }
    }
  }

  private fun deliverPictureLocked(
    grant: PictureGrant, presentation: MirrorPresentation?, id: Int, kind: MirrorPictureNotice.Kind,
    size: MirrorGeometry.Size, target: ShareTarget,
  ) {
    val displayGeneration = pictureAccess.displayGeneration
    if (presentation != null) {
      val notice = MirrorPictureNotice(grant, presentation, id, kind, size, target, displayGeneration)
      scope.launch(Dispatchers.Main) {
        if (pictureBinding?.isCurrent(notice) == true) presentation.mount.deliver(notice)
      }
    } else {
      val first = onFirstFrame
      val resize = onPictureSizeChanged
      scope.launch(Dispatchers.Main) {
        if (pictureBinding != null || lastFrame?.first != id || pictureAccess.display != grant ||
          pictureAccess.displayGeneration != displayGeneration
        ) return@launch
        if (kind == MirrorPictureNotice.Kind.FIRST && onFirstFrame === first) {
          first?.invoke(id, size, target)
        } else if (kind == MirrorPictureNotice.Kind.RESIZE && onPictureSizeChanged === resize) {
          resize?.invoke(id, size)
        }
      }
    }
  }

  fun paneDidChange(pane: MirrorGeometry.Size, fps: Int, localCursor: Boolean) {
    val owner = connectEpoch
    val message = mirrorViewportMessage(pane, localCursor, fps) ?: return
    scope.launch {
      shareMutex.withLock {
        if (connectEpoch != owner || desiredViewport == message) return@withLock
        desiredViewport = message
        enqueueViewportLocked()
      }
    }
  }

  private fun enqueueViewportLocked(replay: Boolean = false) {
    if (replay) committedViewport = null
    if (pendingShare != null) return
    val picture = runningPicture ?: return
    if (picture.window != null) return
    val message = desiredViewport ?: return
    if (committedViewport == message) return
    val payload = JSONObject()
      .put("width", message.width)
      .put("height", message.height)
      .put("localCursor", message.localCursor)
      .put("fps", message.fps)
      .toString()
      .toByteArray()
    enqueueWriteLocked(MirrorWireKind.VIEWPORT, payload, authorize = { committing ->
      if (pendingShare != null || pictureGrantLocked(picture.owner) != picture ||
        desiredViewport != message || committedViewport == message
      ) return@enqueueWriteLocked false
      if (committing) committedViewport = message
      true
    })
  }

  // Input remains disabled until the authenticated control and surface scopes are wired.
  fun sendInput(payload: ByteArray?) {}

  private fun beforeDeadline(deadline: Long): Boolean = deadline - nanoTime() > 0

  private companion object {
    const val DEADLINE_NANOS = 10_000_000_000L
    const val WINDOW_DEADLINE_NANOS = 65_000_000_000L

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
