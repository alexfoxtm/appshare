package expo.modules.appsharemirror

import expo.modules.kotlin.Promise
import expo.modules.kotlin.exception.CodedException
import expo.modules.kotlin.functions.Coroutine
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
      // Round 1: nearby browsing and the Network peer list land with the
      // transport (round 2). Safe to call twice.
    }

    AsyncFunction("stopDiscovery") { }

    AsyncFunction("getMacs") { emptyList<Map<String, Any>>() }

    // MARK: - Connect (§4.2)

    AsyncFunction("connect") Coroutine { macId: String, promise: Promise ->
      try {
        // The saved name for this Mac resolves here (round 2); today the id
        // stands in so the state machine is testable without the store.
        val result = session.connect(macId, macId)
        sendEvent("onConnectionStateChanged", connectionPayload())
        promise.resolve(result)
      } catch (error: MirrorModuleError) {
        promise.reject(CodedException(error.code, error))
      } catch (error: Exception) {
        promise.reject(CodedException("timeout", error))
      }
    }

    AsyncFunction("disconnect") Coroutine { promise: Promise ->
      session.disconnect()
      sendEvent("onConnectionStateChanged", connectionPayload())
      promise.resolve(Unit)
    }

    Function("getConnectionState") { connectionPayload() }

    // MARK: - Share a screen, share an app window (§4.3)

    Function("getSources") { sourcesPayload() }

    AsyncFunction("shareScreen") Coroutine { options: Map<String, Any?>?, promise: Promise ->
      try {
        session.shareScreen(options?.get("displayId") as? String)
        sendEvent("onShareStateChanged", sharePayload())
        promise.resolve(Unit)
      } catch (error: MirrorModuleError) {
        promise.reject(CodedException(error.code, error))
      }
    }

    Function("requestWindowChoices") { options: Map<String, Any?>? ->
      mapOf(
        "offerId" to "",
        "phase" to "denied",
        "catalog" to (options?.get("catalog") as? String ?: "running"),
        "choices" to emptyList<Map<String, Any>>(),
        "page" to 0,
        "pageCount" to 0,
      )
    }

    AsyncFunction("shareWindowChoice") Coroutine { options: Map<String, Any?>, promise: Promise ->
      try {
        val offerId = options["offerId"] as? String
        val choiceId = options["choiceId"] as? String
        if (offerId == null || choiceId == null) {
          promise.reject(CodedException("offerExpired", Exception("That list is no longer live.")))
          return@Coroutine
        }
        session.shareWindow(offerId, choiceId)
        sendEvent("onShareStateChanged", sharePayload())
        promise.resolve(Unit)
      } catch (error: MirrorModuleError) {
        promise.reject(CodedException(error.code, error))
      }
    }

    AsyncFunction("shareWindowId") Coroutine { options: Map<String, Any?>, promise: Promise ->
      try {
        val windowId = (options["windowId"] as? Number)?.toInt()
        if (windowId == null) {
          promise.reject(CodedException("notOffered", Exception("Not connected to this Mac.")))
          return@Coroutine
        }
        session.shareWindowId(windowId)
        sendEvent("onShareStateChanged", sharePayload())
        promise.resolve(Unit)
      } catch (error: MirrorModuleError) {
        promise.reject(CodedException(error.code, error))
      }
    }

    AsyncFunction("stopSharing") Coroutine { promise: Promise ->
      session.stopSharing()
      sendEvent("onShareStateChanged", sharePayload())
      promise.resolve(Unit)
    }

    Function("getShareState") { sharePayload() }

    // MARK: - View (§4.4)

    View(AppShareMirrorView::class) {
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
        val anchor = (options?.get("anchor") as? Map<*, *>)?.let {
          val x = it["x"] as? Number ?: return@let null
          val y = it["y"] as? Number ?: return@let null
          MirrorGeometry.Point(x.toDouble(), y.toDouble())
        }
        view.setZoom(zoom, anchor)
      }
      AsyncFunction("zoomBy") { view: AppShareMirrorView, factor: Double, options: Map<String, Any?>? ->
        val anchor = (options?.get("anchor") as? Map<*, *>)?.let {
          val x = it["x"] as? Number ?: return@let null
          val y = it["y"] as? Number ?: return@let null
          MirrorGeometry.Point(x.toDouble(), y.toDouble())
        }
        view.zoomBy(factor, anchor)
      }
    }

    OnCreate {
      session.onConnection = { sendEvent("onConnectionStateChanged", connectionPayload()) }
      session.onShare = { sendEvent("onShareStateChanged", sharePayload()) }
      session.onSources = { sendEvent("onSourcesChanged", sourcesPayload()) }
    }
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

  private fun sourcesPayload(): Map<String, Any?> = mapOf(
    "screen" to mapOf(
      "offered" to session.sources.screenOffered,
      "displays" to emptyList<Map<String, Any>>(),
      "canControl" to session.sources.canControl,
    ),
    "window" to mapOf("offered" to session.sources.windowOffered),
    "siblings" to emptyList<Map<String, Any>>(),
  )
}
