package expo.modules.appsharemirror

import expo.modules.kotlin.functions.Coroutine
import expo.modules.kotlin.functions.Queues
import expo.modules.kotlin.modules.Module
import expo.modules.kotlin.modules.ModuleDefinition

/**
 * `AppShareMirror`: functions and events for Macs, the connection and what
 * is shared (§4.1–§4.3). Every call returns a Promise; a rejection carries a
 * `MirrorError` (`code` + a line safe to show). Every event has a matching
 * `get…()`, so a screen that mounts late never waits for an event.
 */
class AppShareMirrorModule : Module() {
  private val session: MirrorSession get() = MirrorSessionStore.session

  override fun definition() = ModuleDefinition {
    Name("AppShareMirror")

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

    AsyncFunction("connect").Coroutine { macId: String ->
      ensureObservers()
      // The saved name for this Mac resolves here (round 4); today the id
      // stands in so the state machine is testable without the store.
      session.connect(macId, macId)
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

  private var observersInstalled = false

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
    if (observersInstalled) return
    observersInstalled = true
    session.onConnection = { sendEvent("onConnectionStateChanged", connectionPayload()) }
    session.onShare = { sendEvent("onShareStateChanged", sharePayload()) }
    session.onSources = { sendEvent("onSourcesChanged", sourcesPayload()) }
  }

  private fun anchorOf(options: Map<String, Any?>?): MirrorGeometry.Point? {
    val anchor = options?.get("anchor") as? Map<*, *> ?: return null
    val x = anchor["x"] as? Number ?: return null
    val y = anchor["y"] as? Number ?: return null
    return MirrorGeometry.Point(x.toDouble(), y.toDouble())
  }

  // MARK: - Payloads (the §3 shapes, invariant across devices)

  private fun connectionPayload(): Map<String, Any?> = when (val current = session.connection) {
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
      "window" to mapOf("offered" to sources.windowOffered),
      "siblings" to emptyList<Map<String, Any>>(),
    )
  }
}
