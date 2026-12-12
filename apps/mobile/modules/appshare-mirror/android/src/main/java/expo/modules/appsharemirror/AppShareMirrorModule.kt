package expo.modules.appsharemirror

import com.facebook.react.bridge.ReactContext
import com.facebook.react.common.LifecycleState
import expo.modules.kotlin.functions.Coroutine
import expo.modules.kotlin.functions.Queues
import expo.modules.kotlin.modules.Module
import expo.modules.kotlin.modules.ModuleDefinition
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch

/**
 * `AppShareMirror`: functions and events for Macs, the connection and what
 * is shared (§4.1–§4.3). Async calls return a Promise; a rejection carries a
 * `MirrorError` (`code` + a line safe to show). Every event has a matching
 * `get…()`, so a screen that mounts late never waits for an event.
 */
class AppShareMirrorModule : Module() {
  private val owner = Any()
  private val lifetime get() = MirrorSessionStore.lifetime
  private val session: MirrorSession
    get() = MirrorSessionStore.get(appContext.reactContext ?: throw MirrorModuleError("cancelled", "Cancelled."))

  override fun definition() = ModuleDefinition {
    Name("AppShareMirror")

    OnCreate {
      val react = appContext.reactContext as? ReactContext
      lifetime.create(owner, react?.lifecycleState == LifecycleState.RESUMED)
    }
    OnActivityEntersForeground { lifetime.resume(owner) }
    OnActivityEntersBackground { lifetime.pause(owner) }
    OnDestroy {
      lifetime.destroy(owner)
      CoroutineScope(Dispatchers.Main).launch { removeObservers() }
    }

    Events(
      "onMacsChanged",
      "onConnectionStateChanged",
      "onSourcesChanged",
      "onShareStateChanged",
    )

    // MARK: - Choose a Mac (§4.1)

    AsyncFunction("startDiscovery") {
      // Nearby browsing and the Network peer list land with the transport
      // in a later round. Safe to call twice.
    }

    AsyncFunction("stopDiscovery") { }

    AsyncFunction("getMacs") { emptyList<Map<String, Any>>() }

    // MARK: - Connect (§4.2)

    // The session observer below is the sole publisher of transitions: these
    // calls only resolve or reject. The matching getters serve late screens.
    // Every session call runs on the main queue: the session calls the view
    // from there, and the view reads the session state there too.

    AsyncFunction("isHomeMirrorAvailable").Coroutine { ->
      MirrorSessionStore.awaitHomeSettled()
      appContext.reactContext?.let { MirrorSessionStore.get(it).homeTransport != null } ?: false
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("prepareHomeRoute").Coroutine { macId: String, revision: String ->
      val foreground = lifetime.foreground(owner)
      MirrorSessionStore.awaitHomeSettled()
      ensureObservers()
      require(macId.matches(Regex("[0-9A-HJKMNP-TV-Z]{16}")) && revision.matches(Regex("[A-Za-z0-9_-]{1,96}")))
      session.prepareRoute(macId, foreground, revision)
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("prepareRoute").Coroutine { macId: String ->
      val foreground = lifetime.foreground(owner)
      MirrorSessionStore.awaitHomeSettled()
      ensureObservers()
      session.prepareRoute(macId, foreground)
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("connectRoute").Coroutine { macId: String, attempt: String ->
      val foreground = lifetime.foreground(owner)
      MirrorSessionStore.awaitHomeSettled()
      ensureObservers()
      session.connectRoute(macId, attempt, foreground)
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("releaseRoute").Coroutine { attempt: String ->
      if (lifetime.isModule(owner)) MirrorSessionStore.existing()?.releaseRoute(attempt)
      Unit
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("disconnectRoute").Coroutine { token: String ->
      if (lifetime.isModule(owner)) MirrorSessionStore.existing()?.disconnectRoute(token)
      Unit
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("stopSharingRoute").Coroutine { token: String ->
      if (lifetime.isModule(owner)) MirrorSessionStore.existing()?.stopSharingRoute(token)
      Unit
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("connect").Coroutine { macId: String ->
      val foreground = lifetime.foreground(owner)
      ensureObservers()
      // The saved name for this Mac resolves here (round 4); today the id
      // stands in so the state machine is testable without the store.
      session.connect(macId, macId, foreground)
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("disconnect").Coroutine { ->
      ensureObservers()
      session.disconnect()
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("getConnectionState") {
      ensureObservers()
      connectionPayload()
    }.runOnQueue(Queues.MAIN)

    // MARK: - Share a screen, share an app window (§4.3)

    AsyncFunction("getSources") {
      ensureObservers()
      sourcesPayload()
    }.runOnQueue(Queues.MAIN)

    // Navigation blur must revoke the lease before returning to JavaScript.
    Function("beginRouteFocus") { macId: String -> lifetime.beginRouteFocus(owner, macId) }
    Function("endRouteFocus") { focusId: String -> lifetime.endRouteFocus(owner, focusId) }

    AsyncFunction("shareRoute").Coroutine { token: String, focusId: String, selection: Map<String, Any?> ->
      val focus = lifetime.routeFocus(owner, focusId)
      MirrorSessionStore.awaitHomeSettled()
      if (!focus.isCurrent) throw MirrorModuleError("cancelled", "Cancelled.")
      ensureObservers()
      when (selection["target"]) {
        "screen" -> session.shareScreenRoute(token, focus, selection["displayId"] as? String)
        "macWindow" -> {
          if (selection.size != 1) throw MirrorModuleError("notOffered", "This Mac is not offering that.")
          session.shareMacWindowRoute(token, focus)
        }
        "windowId" -> {
          val id = (selection["windowId"] as? Number)?.toDouble()
          if (id == null || id % 1.0 != 0.0) throw MirrorModuleError("notOffered", "This Mac is not offering that.")
          session.rejectWindowShareRoute(token, focus)
        }
        "windowChoice" -> {
          if (selection["offerId"] !is String || selection["choiceId"] !is String) {
            throw MirrorModuleError("offerExpired", "That list is no longer live.")
          }
          session.rejectWindowShareRoute(token, focus)
        }
        else -> throw MirrorModuleError("notOffered", "This Mac is not offering that.")
      }
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("shareScreen").Coroutine { options: Map<String, Any?>? ->
      ensureObservers()
      session.shareScreen(
        options?.get("displayId") as? String,
        options?.get("control") as? Boolean,
      )
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("requestWindowChoices") { options: Map<String, Any?>? ->
      mapOf(
        "offerId" to "",
        "phase" to "denied",
        "catalog" to (options?.get("catalog") as? String ?: "running"),
        "choices" to emptyList<Map<String, Any>>(),
        "page" to 0,
        "pageCount" to 0,
      )
    }

    AsyncFunction("shareWindowChoice").Coroutine { options: Map<String, Any?> ->
      ensureObservers()
      val offerId = options["offerId"] as? String
      val choiceId = options["choiceId"] as? String
      if (offerId == null || choiceId == null) {
        throw MirrorModuleError("offerExpired", "That list is no longer live.")
      }
      session.shareWindow(offerId, choiceId)
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("shareWindowId").Coroutine { options: Map<String, Any?> ->
      ensureObservers()
      val windowId = (options["windowId"] as? Number)?.toInt()
      if (windowId == null) {
        throw MirrorModuleError("notOffered", "Not connected to this Mac.")
      }
      session.shareWindowId(windowId)
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("stopSharing").Coroutine { ->
      ensureObservers()
      session.stopSharing()
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("getShareState") {
      ensureObservers()
      sharePayload()
    }.runOnQueue(Queues.MAIN)

    // MARK: - View (§4.4)

    View(AppShareMirrorView::class) {
      // JavaScript requests the view as `Mirror`, as on iOS.
      Name("Mirror")

      Events("onViewportChange", "onPictureReady")

      Prop("startAt") { view: AppShareMirrorView, startAt: String? ->
        view.startAt = startAt ?: "fit"
      }
      Prop("pinchEnabled") { view: AppShareMirrorView, pinchEnabled: Boolean? ->
        view.pinchEnabled = pinchEnabled ?: true
      }

      AsyncFunction("getViewport") { view: AppShareMirrorView -> view.currentViewport() }
      AsyncFunction("fit") { view: AppShareMirrorView -> view.fit() }
      AsyncFunction("setZoom") { view: AppShareMirrorView, zoom: Double, options: Map<String, Any?>? ->
        view.setZoom(zoom, anchorOf(options))
      }
      AsyncFunction("zoomBy") { view: AppShareMirrorView, factor: Double, options: Map<String, Any?>? ->
        view.zoomBy(factor, anchorOf(options))
      }
    }

  }

  private var observed: MirrorSession? = null
  private val connectionObserver: (MirrorSession.Connection) -> Unit = {
    if (lifetime.isModule(owner)) sendEvent("onConnectionStateChanged", connectionPayload())
  }
  private val shareObserver: (MirrorSession.Share) -> Unit = {
    if (lifetime.isModule(owner)) sendEvent("onShareStateChanged", sharePayload())
  }
  private val sourcesObserver: (MirrorSession.Sources) -> Unit = {
    if (lifetime.isModule(owner)) sendEvent("onSourcesChanged", sourcesPayload())
  }

  /**
   * Installs the session observers on first use. Every call below runs on
   * the main queue, and every session transition originates from one of
   * them (decoder callbacks only fire during a share), so registration —
   * on the same thread that later reads the observers — always precedes
   * the first state transition. Posting this through a plain Handler would
   * let it wait behind a synchronization barrier while a connect coroutine,
   * on Expo's asynchronous main queue, publishes `connecting` first.
   */
  private fun ensureObservers() {
    if (!lifetime.isModule(owner)) throw MirrorModuleError("cancelled", "Cancelled.")
    if (observed != null) return
    val current = session
    observed = current
    current.onConnection = connectionObserver
    current.onShare = shareObserver
    current.onSources = sourcesObserver
  }

  private fun removeObservers() {
    val current = observed ?: return
    if (current.onConnection === connectionObserver) current.onConnection = null
    if (current.onShare === shareObserver) current.onShare = null
    if (current.onSources === sourcesObserver) current.onSources = null
    observed = null
  }

  private fun anchorOf(options: Map<String, Any?>?): MirrorGeometry.Point? {
    val anchor = options?.get("anchor") as? Map<*, *> ?: return null
    val x = anchor["x"] as? Number ?: return null
    val y = anchor["y"] as? Number ?: return null
    return MirrorGeometry.Point(x.toDouble(), y.toDouble())
  }

  // MARK: - Payloads (the §3 shapes, invariant across devices)

  private fun connectionPayload(): Map<String, Any?> {
    val currentSession = session
    val payload = when (val current = currentSession.connection) {
      is MirrorSession.Connection.Idle -> mapOf("phase" to "idle")
      is MirrorSession.Connection.Connecting -> mapOf("phase" to "connecting", "macId" to current.macId)
      is MirrorSession.Connection.Connected -> mapOf(
        "phase" to "connected",
        "macId" to current.macId,
        "macName" to current.macName,
        "route" to current.route,
      )
      is MirrorSession.Connection.Reconnecting -> mapOf(
        "phase" to "reconnecting", "macId" to current.macId, "attempt" to current.attempt,
      )
      is MirrorSession.Connection.Closed -> mapOf(
        "phase" to "closed",
        "macId" to current.macId,
        "reason" to current.reason,
        "message" to current.message,
        "willRetry" to current.willRetry,
      )
    }
    return currentSession.ownerToken?.let { payload + ("owner" to it) } ?: payload
  }

  private fun sharePayload(): Map<String, Any?> = when (val current = session.share) {
    is MirrorSession.Share.None -> mapOf("phase" to "none")
    is MirrorSession.Share.Starting -> mapOf("phase" to "starting", "target" to current.target)
    is MirrorSession.Share.SharingScreen -> mapOf(
      "phase" to "sharing",
      "target" to "screen",
      "picture" to mapOf("width" to current.picture.width, "height" to current.picture.height),
    )
    is MirrorSession.Share.SharingWindow -> mapOf(
      "phase" to "sharing",
      "target" to "window",
      "app" to current.app,
      "title" to current.title,
      "picture" to mapOf("width" to current.picture.width, "height" to current.picture.height),
    )
    is MirrorSession.Share.Switching -> mapOf("phase" to "switching")
    is MirrorSession.Share.Ended -> mapOf("phase" to "ended", "reason" to current.reason)
  }

  private fun sourcesPayload(): Map<String, Any?> {
    val sources = session.sources
    val screen = buildMap<String, Any?> {
      put("offered", sources.screenOffered)
      put("displays", sources.displays.map { mapOf("id" to it.id, "name" to it.name) })
      put("canControl", sources.canControl)
      sources.displayId?.let { put("currentDisplayId", it) }
    }
    return mapOf(
      "screen" to screen,
      "window" to buildMap {
        put("offered", sources.windowOffered)
        if (sources.macApproval && session.ownerToken != null) put("macApproval", true)
      },
      "siblings" to emptyList<Map<String, Any>>(),
    )
  }
}
