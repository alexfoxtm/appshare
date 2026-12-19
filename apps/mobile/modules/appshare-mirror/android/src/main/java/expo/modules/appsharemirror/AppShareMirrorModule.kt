package expo.modules.appsharemirror

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.hardware.display.DisplayManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.view.Display
import android.os.Handler
import expo.modules.kotlin.Promise
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlin.coroutines.resume
import android.os.Looper
import com.facebook.react.bridge.ReactContext
import com.facebook.react.bridge.WindowFocusChangeListener
import com.facebook.react.common.LifecycleState
import expo.modules.kotlin.functions.Coroutine
import expo.modules.kotlin.functions.Queues
import expo.modules.kotlin.modules.Module
import expo.modules.kotlin.modules.ModuleDefinition
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.runInterruptible
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

/**
 * `AppShareMirror`: functions and events for Macs, the connection and what
 * is shared (§4.1–§4.3). Async calls return a Promise; a rejection carries a
 * `MirrorError` (`code` + a line safe to show). Every event has a matching
 * `get…()`, so a screen that mounts late never waits for an event.
 */
class AppShareMirrorModule : Module() {
  private val owner = Any()
  private val keyRepeat = java.util.concurrent.atomic.AtomicReference<String?>()
  private val terminalDecorFocus = HomeTerminalDecorFocus(owner)
  private var terminalFocusContext: ReactContext? = null
  // One default-network callback per module instance: a coalesced path change
  // is one fast retry, delivered on the main looper like every session call.
  private var pathConnectivity: ConnectivityManager? = null
  private var pathCallback: ConnectivityManager.NetworkCallback? = null
  private var pathNetwork: Network? = null
  // RN's forwarded focus value may be delayed. It is only a chance to discover
  // a newly created decor; the direct listener is the focus authority.
  // RN declares WindowFocusChangeListener as a Kotlin interface, so no SAM lambda.
  private val terminalFocus = object : WindowFocusChangeListener {
    override fun onWindowFocusChange(hasFocus: Boolean) = refreshTerminalWindow()
  }
  private val lifetime get() = MirrorSessionStore.lifetime
  private val session: MirrorSession
    get() = MirrorSessionStore.get(appContext.reactContext ?: throw MirrorModuleError("cancelled", "Cancelled."))

  private fun streamPreferences(values: Map<String, Any?>?): MirrorStreamPreferences? {
    val context = appContext.reactContext
    val display = appContext.currentActivity?.window?.decorView?.display
      ?: context?.getSystemService(DisplayManager::class.java)?.getDisplay(Display.DEFAULT_DISPLAY)
    return MirrorStreamPreferences.resolve(
      values?.get("maxFrameRate"), values?.get("maxStreamLongEdge"), display?.refreshRate,
      context?.getSystemService(PowerManager::class.java)?.isPowerSaveMode == true,
    )
  }

  private fun refreshTerminalWindow() {
    val refresh = Runnable {
      if (lifetime.isModule(owner)) terminalDecorFocus.observe(appContext.currentActivity)
    }
    if (Looper.myLooper() == Looper.getMainLooper()) refresh.run()
    else Handler(Looper.getMainLooper()).post(refresh)
  }

  /**
   * Watch the default network so a retry that waits can dial at once when the
   * path changes. The initial snapshot is not a change; duplicates of one
   * change are coalesced here and the session's floor holds the rest.
   */
  private fun startPathWatch() {
    val connectivity = appContext.reactContext?.getSystemService(ConnectivityManager::class.java) ?: return
    pathNetwork = connectivity.activeNetwork
    val callback = object : ConnectivityManager.NetworkCallback() {
      override fun onAvailable(network: Network) {
        if (pathNetwork == network) return
        pathNetwork = network
        MirrorSessionStore.existing()?.onNetworkPathChanged()
      }

      override fun onLost(network: Network) {
        // Dialing with no network would spend one of the few attempts; onAvailable dials.
        if (pathNetwork == network) pathNetwork = null
      }
    }
    try {
      connectivity.registerDefaultNetworkCallback(callback, Handler(Looper.getMainLooper()))
      pathConnectivity = connectivity
      pathCallback = callback
    } catch (_: SecurityException) {
      // No ACCESS_NETWORK_STATE: the retry keeps its plain backoff.
    }
  }

  private fun stopPathWatch() {
    val connectivity = pathConnectivity ?: return
    pathCallback?.let {
      try {
        connectivity.unregisterNetworkCallback(it)
      } catch (_: IllegalArgumentException) {
      }
    }
    pathConnectivity = null
    pathCallback = null
    pathNetwork = null
  }

  /**
   * The Files screen holds the screen on only while a file is really sending.
   * The session calls this from its own thread; the window flag is main-thread.
   */
  private fun keepScreenOn(on: Boolean) {
    val activity = appContext.currentActivity ?: return
    val apply = Runnable {
      val window = activity.window ?: return@Runnable
      if (on) {
        window.addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
      } else {
        window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
      }
    }
    if (Looper.myLooper() == Looper.getMainLooper()) apply.run()
    else Handler(Looper.getMainLooper()).post(apply)
  }

  override fun definition() = ModuleDefinition {
    Name("AppShareMirror")

    OnCreate {
      val react = appContext.reactContext as? ReactContext
      val resumed = react?.lifecycleState == LifecycleState.RESUMED
      lifetime.create(owner, resumed)
      // Start from the real state: a module created in the background admits
      // nothing, and a replacement retires the previous module's reservation.
      HomeTerminalAdmission.bindModule(owner, resumed)
      terminalFocusContext = react
      react?.addWindowFocusChangeListener(terminalFocus)
      refreshTerminalWindow()
      val stale = HomeTerminalRegistry.bindModule(owner, resumed)
      if (stale.isNotEmpty()) Handler(Looper.getMainLooper()).post { stale.forEach { it.onHostDestroy() } }
      startPathWatch()
      HomeFileRegistry.bindModule(owner, resumed)
    }
    OnActivityEntersForeground {
      if (lifetime.isModule(owner)) {
        clearStopWatch()
        lifetime.resume(owner)
        refreshTerminalWindow()
        HomeTerminalAdmission.setForeground(owner, true)
        HomeTerminalRegistry.onForeground()
        // A retry that survived a brief inactive period dials at once on return.
        MirrorSessionStore.existing()?.onAppReturnedToForeground()
        HomeFileRegistry.onForeground()
      }
    }
    OnActivityEntersBackground {
      if (lifetime.isModule(owner)) {
        // A pause is not a leave. The shade, split screen and pop-up view all
        // keep the app on screen, and Android calls onPause for every one of
        // them. Only the Activity's stop ends the session, the Terminal and
        // Files; watchForRealStop reports it.
        watchForRealStop()
      }
    }
    OnDestroy {
      stopPathWatch()
      clearStopWatch()
      terminalFocusContext?.removeWindowFocusChangeListener(terminalFocus)
      terminalFocusContext = null
      Handler(Looper.getMainLooper()).post { terminalDecorFocus.close() }
      if (lifetime.isModule(owner)) {
        HomeTerminalAdmission.releaseModule(owner)
        HomeFileRegistry.destroy(owner)
        lifetime.destroy(owner)
        // Captured now, on this exact module, and cleaned on main: a late
        // destroy from a replaced module never touches the current one.
        val captured = HomeTerminalRegistry.destroy(owner)
        Handler(Looper.getMainLooper()).post {
          captured.forEach { it.onHostDestroy() }
          removeObservers()
        }
      } else {
        Handler(Looper.getMainLooper()).post { removeObservers() }
      }
    }

    Events(*HOME_EVENTS.toTypedArray())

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

    AsyncFunction("connectRoute").Coroutine { macId: String, attempt: String, macName: String? ->
      val foreground = lifetime.foreground(owner)
      MirrorSessionStore.awaitHomeSettled()
      ensureObservers()
      session.connectRoute(macId, attempt, foreground, macName)
    }.runOnQueue(Queues.MAIN)

    // The exact terminal fact of one attempt, read after its close: Android
    // now names a Home refusal or start outcome as iOS always could. Read on
    // the JS queue like getSources/getConnectionState.
    Function("currentHomeRouteFailure") { macId: String, attempt: String ->
      if (lifetime.isModule(owner)) MirrorSessionStore.existing()?.currentHomeRouteFailure(macId, attempt)
      else null
    }

    Function("currentMirrorStartOutcome") { macId: String, attempt: String ->
      if (lifetime.isModule(owner)) MirrorSessionStore.existing()?.currentMirrorStartOutcome(macId, attempt)
      else null
    }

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

    // MARK: - Control (mirrorControlConsent)

    // The token stays native: these calls carry only the route owner, focus
    // and the local presentation revision. State follows the authoritative
    // source event, never a resolved promise.
    AsyncFunction("requestRouteControl").Coroutine { token: String, focusId: String, revision: String ->
      val focus = lifetime.routeFocus(owner, focusId)
      ensureObservers()
      session.requestControlRoute(token, focus, revision)
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("takeRouteControl").Coroutine { token: String, focusId: String ->
      val focus = lifetime.routeFocus(owner, focusId)
      ensureObservers()
      session.takeControlRoute(token, focus)
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("stopRouteControl").Coroutine { token: String, focusId: String, revision: String ->
      val focus = lifetime.routeFocus(owner, focusId)
      ensureObservers()
      session.stopControlRoute(token, focus, revision)
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("setMirrorAudio").Coroutine {
        token: String, focusId: String, revision: String, feature: String, enabled: Boolean ->
      val focus = lifetime.routeFocus(owner, focusId)
      ensureObservers()
      session.setMirrorAudio(token, focus, revision, feature, enabled) {
        val permissions = appContext.permissions ?: throw MirrorModuleError("notOffered", "Microphone unavailable.")
        suspendCancellableCoroutine { result ->
          permissions.askForPermissions({ result.resume(Unit) }, Manifest.permission.RECORD_AUDIO)
        }
      }
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("setOnlyDisplay").Coroutine { token: String, focusId: String, revision: String, enabled: Boolean ->
      val focus = lifetime.routeFocus(owner, focusId)
      ensureObservers()
      session.setOnlyDisplay(token, focus, revision, enabled)
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("setRouteKeyboard").Coroutine { token: String, focusId: String, visible: Boolean, revision: String ->
      val focus = lifetime.routeFocus(owner, focusId)
      ensureObservers()
      session.setControlKeyboardRoute(token, focus, visible, revision)
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("dismissKeyboard").Coroutine { token: String? ->
      ensureObservers()
      session.dismissLocalKeyboard(token)
    }.runOnQueue(Queues.MAIN)

    Function("beginKeyRepeat") {
      java.util.UUID.randomUUID().toString().also { keyRepeat.set(it) }
    }
    Function("endKeyRepeat") { id: String ->
      keyRepeat.updateAndGet { if (it == id) null else it }
      Unit
    }
    AsyncFunction("sendRouteKey").Coroutine { token: String, focusId: String, usage: Int, modifiers: Long, revision: String, repeatId: String ->
      val focus = lifetime.routeFocus(owner, focusId)
      ensureObservers()
      val repeating = repeatId.takeIf { it.isNotEmpty() }?.let { id -> { keyRepeat.get() == id } }
      session.sendControlKeyRoute(token, focus, usage, modifiers, revision, repeating)
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("sendRouteText").Coroutine { token: String, focusId: String, text: String, revision: String ->
      val focus = lifetime.routeFocus(owner, focusId)
      ensureObservers()
      session.sendControlTextRoute(token, focus, text, revision)
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("setRouteInputMode").Coroutine { token: String, focusId: String, mode: String, revision: String ->
      val focus = lifetime.routeFocus(owner, focusId)
      ensureObservers()
      session.setInputModeRoute(token, focus, mode, revision)
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("selectSpace").Coroutine {
        token: String, focusId: String, ownership: String, revision: String, space: String ->
      val focus = lifetime.routeFocus(owner, focusId)
      ensureObservers()
      mapOf("outcome" to session.selectSpace(token, focus, ownership, revision, space).outcome)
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

    // The icons kept for the live choices list, so a screen that mounts late
    // never waits for the event. Empty on a Mac that sends none.
    AsyncFunction("getWindowArtwork").Coroutine { ->
      ensureObservers()
      session.windowArtworkSnapshot().map {
        mapOf("offerId" to it.offerId, "choiceId" to it.choiceId, "kind" to it.kind, "uri" to it.uri)
      }
    }.runOnQueue(Queues.MAIN)

    // Navigation blur must revoke the lease before returning to JavaScript.
    Function("beginRouteFocus") { macId: String ->
      lifetime.beginRouteFocus(owner, macId)?.also {
        MirrorSessionStore.existing()?.routeFocusChanged()
      }
    }
    Function("endRouteFocus") { focusId: String -> lifetime.endRouteFocus(owner, focusId) }

    AsyncFunction("shareRoute").Coroutine { token: String, focusId: String, selection: Map<String, Any?> ->
      val focus = lifetime.routeFocus(owner, focusId)
      val screenSession = if (selection["target"] == "screen") MirrorSessionStore.existing() else null
      val epoch = screenSession?.streamEpoch
      MirrorSessionStore.awaitHomeSettled()
      if (!focus.isCurrent) throw MirrorModuleError("cancelled", "Cancelled.")
      ensureObservers()
      when (selection["target"]) {
        "screen" -> {
          if (screenSession == null || screenSession !== session || epoch == null) {
            throw MirrorModuleError("cancelled", "Cancelled.")
          }
          screenSession.shareScreenRoute(
            token, focus, selection["displayId"] as? String, streamPreferences(selection), epoch,
          )
        }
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
          val offerId = selection["offerId"] as? String
          val choiceId = selection["choiceId"] as? String
          if (selection.size != 3 || offerId == null || choiceId == null) {
            throw MirrorModuleError("offerExpired", "That list is no longer live.")
          }
          session.shareWindowChoiceRoute(token, focus, offerId, choiceId)
        }
        else -> throw MirrorModuleError("notOffered", "This Mac is not offering that.")
      }
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("shareScreen").Coroutine { options: Map<String, Any?>? ->
      ensureObservers()
      session.shareScreen(
        options?.get("displayId") as? String,
        options?.get("control") as? Boolean,
        streamPreferences(options),
      )
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("shareWindowChoice").Coroutine { options: Map<String, Any?> ->
      ensureObservers()
      val offerId = options["offerId"] as? String
      val choiceId = options["choiceId"] as? String
      if (offerId == null || choiceId == null) {
        throw MirrorModuleError("offerExpired", "That list is no longer live.")
      }
      session.shareWindow(offerId, choiceId)
    }.runOnQueue(Queues.MAIN)

    // One drawn row's still ask. The session re-checks the live offer and
    // returns without sending on any doubt; an absent or stale list is
    // silence, never a rejection.
    AsyncFunction("requestWindowStill").Coroutine { options: Map<String, Any?> ->
      ensureObservers()
      val offerId = options["offerId"] as? String
      val choiceId = options["choiceId"] as? String
      if (offerId != null && choiceId != null) {
        session.requestWindowStill(offerId, choiceId)
      }
    }.runOnQueue(Queues.MAIN)

    // The installed-app section's catalog ask. The session re-checks the live
    // exact offer; a stale or other offer is an empty list, never an error.
    AsyncFunction("requestInstalledApps").Coroutine { options: Map<String, Any?> ->
      ensureObservers()
      val offerId = options["offerId"] as? String
      if (offerId == null) {
        emptyList<Map<String, Any?>>()
      } else {
        session.requestInstalledApps(offerId).map { row ->
          buildMap<String, Any?> {
            put("id", row.id)
            put("app", row.app)
            row.iconPNG?.let { put("icon", "data:image/png;base64,$it") }
          }
        }
      }
    }.runOnQueue(Queues.MAIN)

    // One installed row's open ask. The session sends only for the live exact
    // offer and a row it listed; every other answer is couldNotOpen.
    AsyncFunction("openInstalledApp").Coroutine { options: Map<String, Any?> ->
      ensureObservers()
      val offerId = options["offerId"] as? String
      val choiceId = options["choiceId"] as? String
      val reply = if (offerId == null || choiceId == null) {
        null
      } else {
        session.openInstalledApp(offerId, choiceId)
      }
      buildMap<String, Any?> {
        put("outcome", reply?.outcome ?: "couldNotOpen")
        reply?.note?.let { put("note", it) }
      }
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

    // The last slow-link verdict, so a screen that mounts late never waits
    // for an event. Absent on a native build before it: JS shows nothing.
    AsyncFunction("getSlowLink") {
      ensureObservers()
      session.isSlowLink
    }.runOnQueue(Queues.MAIN)

    // MARK: - Stream quality (host settings, kinds 16/17)
    //
    // The Mac's own settings are the only quality state: these read them and
    // change one field. No call here shares, resizes or reopens anything.

    AsyncFunction("getHostSettings") {
      ensureObservers()
      hostSettingsPayload()
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("changeQuality").Coroutine { bitrate: Double? ->
      val exact = bitrate?.let {
        if (!it.isFinite() || it % 1.0 != 0.0 || it <= 0 || it > Int.MAX_VALUE) {
          throw MirrorModuleError("notOffered", "This Mac is not offering that.")
        }
        it.toInt()
      }
      ensureObservers()
      val answer = session.changeQuality(exact)
      qualityAnswerPayload(answer)
    }.runOnQueue(Queues.MAIN)

    // One row's change: maxFPS, bitrate or captureScale; a null value returns
    // it to Auto. The session checks the value against the Mac's own choices.
    AsyncFunction("changeQualityField").Coroutine { field: String, value: Double? ->
      val exact = when (field) {
        "maxFPS" -> MirrorQualityField.MAX_FPS
        "bitrate" -> MirrorQualityField.BITRATE
        "captureScale" -> MirrorQualityField.CAPTURE_SCALE
        else -> throw MirrorModuleError("notOffered", "This Mac is not offering that.")
      }
      ensureObservers()
      qualityAnswerPayload(session.changeQualityField(exact, value))
    }.runOnQueue(Queues.MAIN)

    // MARK: - Select text

    // The still is native-only: JavaScript asks whether this device can show
    // it, then shows it on the live view. The frame itself never crosses.
    Function("isTextSelectionSupported") { true }

    AsyncFunction("beginTextSelection").Coroutine { ->
      AppShareMirrorView.beginLiveTextSelection()
    }.runOnQueue(Queues.MAIN)

    // MARK: - View (§4.4)

    View(AppShareMirrorView::class) {
      // JavaScript requests the view as `Mirror`, as on iOS.
      Name("Mirror")

      Events(
        "onViewportChange", "onPictureReady", "onTakeControl", "onDropFiles", "onNotice",
        "onTextSelectionChange",
      )

      Prop("startAt") { view: AppShareMirrorView, startAt: String? ->
        view.startAt = startAt ?: "fit"
      }
      Prop("pinchEnabled") { view: AppShareMirrorView, pinchEnabled: Boolean? ->
        view.pinchEnabled = pinchEnabled ?: true
      }
      Prop("maxFrameRate") { view: AppShareMirrorView, maxFrameRate: Int? ->
        view.maxFrameRate = maxFrameRate
      }
      Prop("maxStreamLongEdge") { view: AppShareMirrorView, value: Int? ->
        view.maxStreamLongEdge = value
      }
      Prop("matchRequestSize") { view: AppShareMirrorView, value: Map<String, Any?>? ->
        val width = (value?.get("width") as? Number)?.toDouble()
        val height = (value?.get("height") as? Number)?.toDouble()
        view.matchRequestSize =
          if (width == null || height == null) null else MirrorGeometry.Size(width, height)
      }
      OnViewDidUpdateProps { view: AppShareMirrorView ->
        view.sendStreamPreferences()
        view.sendMatchRequestSize()
      }
      OnViewDestroys { view: AppShareMirrorView ->
        view.resetForRecycle()
      }

      AsyncFunction("getViewport") { view: AppShareMirrorView -> view.currentViewport() }
      AsyncFunction("fit") { view: AppShareMirrorView, options: Map<String, Any?>? ->
        view.fit(MirrorZoomAnimation.animatedOf(options))
      }
      AsyncFunction("setZoom") { view: AppShareMirrorView, zoom: Double, options: Map<String, Any?>? ->
        view.setZoom(zoom, anchorOf(options), MirrorZoomAnimation.animatedOf(options))
      }
      AsyncFunction("fill") { view: AppShareMirrorView, options: Map<String, Any?>? ->
        view.fill(MirrorZoomAnimation.animatedOf(options))
      }
      AsyncFunction("zoomBy") { view: AppShareMirrorView, factor: Double, options: Map<String, Any?>? ->
        view.zoomBy(factor, anchorOf(options), MirrorZoomAnimation.animatedOf(options))
      }
      // The Flex control surface's samples: surface dp in, frame fractions
      // through the same Touchpad interpreter the picture's touches use.
      AsyncFunction("trackpadEvent") {
        view: AppShareMirrorView, phase: String, time: Double, surfaceWidth: Double, x: Double, y: Double ->
        view.trackpadEvent(phase, time, surfaceWidth, x, y)
      }.runOnQueue(Queues.MAIN)
    }

    // MARK: - Send files (§ files)
    //
    // One dedicated files-only link per owner. The picks are opened while the
    // picker's grant is live and never cross to JavaScript as URIs.

    AsyncFunction("openHomeFiles").Coroutine { ownerToken: Int, macId: String, revision: String ->
      try {
        val context = appContext.reactContext ?: throw MirrorModuleError("cancelled", "Cancelled.")
        MirrorSessionStore.awaitHomeSettled()
        if (!lifetime.isModule(owner)) throw MirrorModuleError("cancelled", "Cancelled.")
        require(macId.matches(Regex("[0-9A-HJKMNP-TV-Z]{16}")) && revision.matches(Regex("[A-Za-z0-9_-]{1,96}")))
        // The same owner is the same session: Try Again reconnects and keeps the
        // picks from every closed or failed link state, and never leaks a second
        // picks folder.
        val existing = HomeFileRegistry.session(ownerToken)
        if (existing != null && existing.macId == macId && existing.revision == revision) {
          existing.reconnectForStatus()
          return@Coroutine
        }
        val source = MirrorSessionStore.homeSource()
          ?: throw MirrorModuleError("homeRouteUnavailable", "This saved Mac isn’t available on your local network.")
        val info = context.packageManager.getPackageInfo(context.packageName, 0)
        val hello = MirrorNegotiatedHello(
          info.versionName ?: "0", info.longVersionCode.toString(), 1, Build.MODEL ?: "Android",
          filesOnly = true,
        )
        // The sweep and lock of the copies folder are disk work, never main-thread.
        val picks = withContext(Dispatchers.IO) {
          HomeFilePicks(java.io.File(context.cacheDir, "appshare-send"))
        }
        val session = HomeFileRegistry.open(
          owner, ownerToken, macId, revision, source, hello, picks,
          keepAwake = ::keepScreenOn,
        ) { event ->
          if (lifetime.isModule(owner)) sendEvent("homeFiles", homeFilesPayload(event))
        } ?: throw MirrorModuleError("cancelled", "Cancelled.")
        session.start()
      } catch (cancelled: kotlinx.coroutines.CancellationException) {
        throw cancelled
      } catch (_: Exception) {
        // The screen fires this call and never reads its promise: a rejection
        // would leave it on "Connecting…" for ever. Say the link is unreachable.
        val session = HomeFileRegistry.session(ownerToken)
        if (session != null) {
          session.unreachable()
        } else if (lifetime.isModule(owner)) {
          sendEvent("homeFiles", homeFilesPayload(HomeFilesEvent(
            owner = ownerToken,
            link = HomeFileLink.UNREACHABLE,
            sending = false,
            stop = null,
            folder = null,
            items = emptyList(),
          )))
        }
      }
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("sendHomeFiles") { ownerToken: Int, ids: List<String> ->
      HomeFileRegistry.session(ownerToken)?.send(ids)
      Unit
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("stopHomeFiles") { ownerToken: Int ->
      HomeFileRegistry.session(ownerToken)?.stop()
      Unit
    }.runOnQueue(Queues.MAIN)

    Function("removeHomeFile") { ownerToken: Int, id: String ->
      HomeFileRegistry.session(ownerToken)?.remove(id)
      Unit
    }

    AsyncFunction("closeHomeFiles").Coroutine { ownerToken: Int ->
      // A system picker cannot be dismissed from here, so its late result is
      // dropped and the waiting promise is answered as nothing picked.
      val waiting = pendingPicks.filterValues { it.owner == ownerToken }.keys.toList()
      for (request in waiting) {
        pendingPicks.remove(request)?.promise?.resolve(mapOf("added" to 0, "refused" to 0))
      }
      HomeFileRegistry.remove(ownerToken)?.let { session ->
        withContext(Dispatchers.IO) { session.close() }
      }
      Unit
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("pickHomeFiles") { ownerToken: Int, kind: String, promise: Promise ->
      if (HomeFileRegistry.session(ownerToken) == null) {
        throw MirrorModuleError("cancelled", "Open the file screen first.")
      }
      val activity = appContext.currentActivity
        ?: throw MirrorModuleError("cancelled", "Cancelled.")
      val intent = when (kind) {
        "photos" -> HomeFilePicker.photos(Build.VERSION.SDK_INT)
        "files" -> HomeFilePicker.files()
        else -> throw MirrorModuleError("notOffered", "That picker is not available.")
      }
      intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
      val request = nextPickRequest()
      pendingPicks[request] = PendingPick(ownerToken, promise)
      try {
        activity.startActivityForResult(intent, request)
      } catch (error: Exception) {
        pendingPicks.remove(request)
        throw error
      }
    }.runOnQueue(Queues.MAIN)

    OnActivityResult { activity, (requestCode, resultCode, data) ->
      val pending = pendingPicks.remove(requestCode) ?: return@OnActivityResult
      val session = HomeFileRegistry.session(pending.owner)
      val context = activity ?: appContext.reactContext
      if (resultCode != Activity.RESULT_OK || data == null || session == null || context == null) {
        pending.promise.resolve(mapOf("added" to 0, "refused" to 0))
        return@OnActivityResult
      }
      // The same URI can arrive in both data and clipData.
      val uris = LinkedHashSet<Uri>()
      data.clipData?.let { clip ->
        for (index in 0 until clip.itemCount) uris.add(clip.getItemAt(index).uri)
      }
      data.data?.let { uris.add(it) }
      // Opening up to 50 provider descriptors is I/O: never on the main thread,
      // and one stuck provider must not hang the app.
      CoroutineScope(Dispatchers.IO).launch {
        var added = 0
        var refused = 0
        for (uri in uris) {
          val source = withTimeoutOrNull(PICK_OPEN_TIMEOUT_MILLIS) {
            runInterruptible { AndroidHomeFileSource.open(context, uri) }
          }
          if (source != null && session.add(source) != null) added++ else refused++
        }
        // The picker backgrounded the app; the list stays and the link is
        // reacquired for status only. Nothing sends without a new tap.
        session.reconnectForStatus()
        withContext(Dispatchers.Main) {
          pending.promise.resolve(mapOf("added" to added, "refused" to refused))
        }
      }
    }

    // A file dropped on the Mirror is a send: the view opened the URIs while
    // the drop's grant was live, and the run this screen just opened adopts
    // them. One row per file; the ids go back so the screen can send them.
    AsyncFunction("adoptHomeFileDrop") { ownerToken: Int, token: String ->
      val sources = MirrorDropStaging.adopt(token) ?: return@AsyncFunction emptyList<String>()
      val session = HomeFileRegistry.session(ownerToken)
      if (session == null) {
        sources.forEach { runCatching { it.close() } }
        return@AsyncFunction emptyList<String>()
      }
      sources.mapNotNull { source -> session.add(source) }
    }.runOnQueue(Queues.MAIN)

    Function("discardHomeFileDrop") { token: String ->
      MirrorDropStaging.discard(token)
      Unit
    }

    // MARK: - Dedicated Terminal admission (§ terminal)
    //
    // Native admission for the named Terminal view: one exact reserved owner,
    // a synchronous exit fence, and ordered fixed keys. No text crosses.

    // Mandatory before the view renders; busy, invalid or retired owners refuse.
    Function("reserveHomeTerminal") { owner: String, macId: String, revision: String ->
      val reserved = HomeTerminalAdmission.reserve(
        owner,
        macId,
        revision,
        installed = lifetime.isModule(this@AppShareMirrorModule.owner) &&
          MirrorSessionStore.homeSource() != null,
        module = this@AppShareMirrorModule.owner,
        window = terminalDecorFocus.windowFor(appContext.currentActivity),
      )
      // The synchronous admission fence re-runs the pending view's start checks.
      if (reserved) {
        Handler(Looper.getMainLooper()).post {
          HomeTerminalRegistry.admissionChanged(this@AppShareMirrorModule.owner)
        }
      }
      reserved
    }

    // Synchronous fence, then cleanup in the native UI context. The fence is
    // final even for a reservation that was never attached; the posted cleanup
    // finds only an exact pending or active owner of this module.
    Function("cancelHomeTerminal") { owner: String ->
      HomeTerminalAdmission.cancelClaim(owner, this@AppShareMirrorModule.owner)?.let { claim ->
        Handler(Looper.getMainLooper()).post { HomeTerminalRegistry.cancel(claim) }
      }
      Unit
    }

    // The existing eight-key contract, extended to the Mac toolbar's keys.
    AsyncFunction("sendHomeTerminalKey").Coroutine { owner: String, sequence: Double, key: String ->
      val exact = exactSequence(sequence)
      exact != null && HomeTerminalRegistry.sendKey(this@AppShareMirrorModule.owner, owner, exact, key)
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("sendHomeTerminalKeyForPresentation").Coroutine {
        owner: String, sequence: Double, key: String, generation: Double ->
      val exact = exactSequence(sequence)
      val observed = exactSequence(generation)
      exact != null && observed != null &&
        HomeTerminalRegistry.sendKey(this@AppShareMirrorModule.owner, owner, exact, key, observed)
    }.runOnQueue(Queues.MAIN)

    // An owned confirmation (leave/end Alert) is an app window over the
    // Terminal, not a leave: while it holds, the 120s foreground bound never
    // runs under a pending answer. Each opening owns its token.
    Function("holdHomeTerminalConfirmation") { owner: String, token: Double, held: Boolean ->
      val exact = token.toLong()
      Handler(Looper.getMainLooper()).post {
        HomeTerminalRegistry.holdConfirmation(this@AppShareMirrorModule.owner, owner, exact, held)
      }
      Unit
    }

    // Read-only reconciliation when RN focus and native view events arrive
    // in a different order. Never opens or resumes an attachment.
    AsyncFunction("currentHomeTerminalInputPresentation") { terminalOwner: String ->
      HomeTerminalRegistry.inputPresentation(owner, terminalOwner)
    }.runOnQueue(Queues.MAIN)

    // MARK: - Dedicated Terminal (§ terminal)
    //
    // A second named view on the same module. The default `Mirror` view keeps
    // resolving exactly as before. Only lifecycle, status and style cross to
    // JS: the terminal's input, output, IME and capture stay native.
    View(HomeTerminalView::class) {
      Name("HomeTerminal")

      Events("onStatus")

      Prop("selection") { view: HomeTerminalView, selection: Map<String, Any?>? ->
        view.setSelection(this@AppShareMirrorModule.owner, selection)
      }
      Prop("terminalStyle") { view: HomeTerminalView, style: Map<String, Any?>? ->
        view.terminalStyle = style
      }
      Prop("viewerActive") { view: HomeTerminalView, viewerActive: Boolean ->
        view.viewerActive = viewerActive
      }

      OnViewDestroys { view: HomeTerminalView ->
        view.cleanup()
      }
    }

  }

  private var observed: MirrorSession? = null
  private class PendingPick(val owner: Int, val promise: Promise)
  private val pendingPicks = HashMap<Int, PendingPick>()
  private var pickSequence = 6300
  /** Watches a paused activity for the real stop that ends a Files send. */
  private var fileStopObserver: androidx.lifecycle.LifecycleEventObserver? = null
  private var fileStopLifecycle: androidx.lifecycle.Lifecycle? = null
  companion object {
    private const val PICK_OPEN_TIMEOUT_MILLIS = 5_000L

    /**
     * Every event this module sends. Expo refuses a send for a name that is
     * not declared here, before the screen can hear anything.
     */
    internal val HOME_EVENTS = listOf(
      "onConnectionStateChanged", "onSourcesChanged", "onShareStateChanged",
      "onHostSettingsChanged", "onSlowLinkChanged", "onWindowArtwork", "onTextInputFocus",
      "onActivityStopped", "homeFiles",
    )
  }

  private fun nextPickRequest(): Int {
    while (pendingPicks.containsKey(pickSequence)) {
      pickSequence = if (pickSequence >= 65_000) 6300 else pickSequence + 1
    }
    return pickSequence
  }

  /**
   * The Activity stopped: the app is really gone (home, another full app,
   * screen lock), never just paused. A rotation stops and rebuilds it, and is
   * not a background either. This is where the session, the Terminal and a
   * Files send end, and the JS route is told to retire.
   */
  private fun watchForRealStop() {
    clearStopWatch()
    val lifecycle = (appContext.currentActivity as? androidx.lifecycle.LifecycleOwner)?.lifecycle
      ?: return
    val observer = androidx.lifecycle.LifecycleEventObserver { source, event ->
      val changing = (source as? Activity)?.isChangingConfigurations == true
      if (endsFilesSendOnStop(event, changing) && lifetime.isModule(owner)) {
        clearStopWatch()
        // A stopped app never keeps the frozen still: its frame goes with it.
        AppShareMirrorView.endLiveTextSelection()
        // Fence unopened admissions, then let an opened Terminal suspend its exact owner.
        HomeTerminalAdmission.setForeground(owner, false)
        lifetime.pause(owner)
        HomeTerminalRegistry.onBackground()
        HomeFileRegistry.onBackground()
        sendEvent("onActivityStopped", emptyMap<String, Any?>())
      }
    }
    lifecycle.addObserver(observer)
    fileStopObserver = observer
    fileStopLifecycle = lifecycle
  }

  private fun clearStopWatch() {
    val observer = fileStopObserver ?: return
    fileStopLifecycle?.removeObserver(observer)
    fileStopObserver = null
    fileStopLifecycle = null
  }

  private val connectionObserver: (MirrorSession.Connection) -> Unit = {
    if (lifetime.isModule(owner)) sendEvent("onConnectionStateChanged", connectionPayload())
  }
  private val shareObserver: (MirrorSession.Share) -> Unit = {
    if (lifetime.isModule(owner)) sendEvent("onShareStateChanged", sharePayload())
  }
  private val sourcesObserver: (MirrorSession.Sources) -> Unit = {
    if (lifetime.isModule(owner)) sendEvent("onSourcesChanged", sourcesPayload())
  }
  private val hostSettingsObserver: (MirrorHostSettings) -> Unit = {
    if (lifetime.isModule(owner)) sendEvent("onHostSettingsChanged", hostSettingsPayload())
  }
  private val slowLinkObserver: (Boolean) -> Unit = { slow ->
    if (lifetime.isModule(owner)) sendEvent("onSlowLinkChanged", mapOf("slow" to slow))
  }
  private val windowArtworkObserver: (MirrorWindowArtwork) -> Unit = { artwork ->
    if (lifetime.isModule(owner)) {
      sendEvent(
        "onWindowArtwork",
        mapOf(
          "offerId" to artwork.offerId, "choiceId" to artwork.choiceId,
          "kind" to artwork.kind, "uri" to artwork.uri,
        ),
      )
    }
  }
  /** The Mac's text focus: editability and the caret's frame in points, never field text. */
  private val textInputFocusObserver: (MirrorTextInputFocus) -> Unit = { focus ->
    if (lifetime.isModule(owner)) {
      val payload = mutableMapOf<String, Any?>("editable" to focus.editable)
      focus.frame?.let {
        payload["frame"] = mapOf("x" to it.x, "y" to it.y, "width" to it.width, "height" to it.height)
      }
      sendEvent("onTextInputFocus", payload)
    }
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
    current.onHostSettings = hostSettingsObserver
    current.onSlowLink = slowLinkObserver
    current.onWindowArtwork = windowArtworkObserver
    current.onTextInputFocus = textInputFocusObserver
  }

  private fun removeObservers() {
    val current = observed ?: return
    if (current.onConnection === connectionObserver) current.onConnection = null
    if (current.onShare === shareObserver) current.onShare = null
    if (current.onSources === sourcesObserver) current.onSources = null
    if (current.onHostSettings === hostSettingsObserver) current.onHostSettings = null
    if (current.onSlowLink === slowLinkObserver) current.onSlowLink = null
    if (current.onWindowArtwork === windowArtworkObserver) current.onWindowArtwork = null
    if (current.onTextInputFocus === textInputFocusObserver) current.onTextInputFocus = null
    observed = null
  }

  /** A finite positive whole number that still fits a Long, or null. */
  private fun exactSequence(value: Double): Long? {
    if (!value.isFinite() || value <= 0 || value % 1.0 != 0.0 || value > Long.MAX_VALUE.toDouble()) {
      return null
    }
    return value.toLong()
  }

  private fun anchorOf(options: Map<String, Any?>?): MirrorGeometry.Point? {
    val anchor = options?.get("anchor") as? Map<*, *> ?: return null
    val x = anchor["x"] as? Number ?: return null
    val y = anchor["y"] as? Number ?: return null
    return MirrorGeometry.Point(x.toDouble(), y.toDouble())
  }

  // MARK: - Payloads (the §3 shapes, invariant across devices)

  private fun homeFilesPayload(event: HomeFilesEvent): Map<String, Any?> = buildMap {
    put("owner", event.owner)
    put("link", event.link.wire)
    put("sending", event.sending)
    event.stop?.let { put("stop", it.wire) }
    event.folder?.let { put("folder", it) }
    put("items", event.items.map { item ->
      buildMap<String, Any?> {
        put("id", item.id)
        put("name", item.name)
        item.bytes?.let { put("bytes", it) }
        put("state", item.state.wire)
        put("sentBytes", item.sentBytes)
        item.savedName?.let { put("savedName", it) }
        item.reason?.let { put("reason", it.wire) }
      }
    })
  }

  private fun connectionPayload(): Map<String, Any?> {
    val currentSession = session
    val payload = when (val current = currentSession.connection) {
      is MirrorSession.Connection.Idle -> mapOf("phase" to "idle")
      is MirrorSession.Connection.Connecting -> mapOf("phase" to "connecting", "macId" to current.macId)
      is MirrorSession.Connection.Connected -> mapOf(
        "phase" to "connected",
        "macId" to current.macId,
        "macName" to current.macName,
      )
      is MirrorSession.Connection.Reconnecting -> mapOf(
        "phase" to "reconnecting", "macId" to current.macId, "attempt" to current.attempt,
      )
      is MirrorSession.Connection.Closed -> mapOf(
        "phase" to "closed",
        "macId" to current.macId,
        "reason" to current.reason,
        "message" to current.message,
      ) + if (current.reason == "windowClosed") {
        mapOf("endedOwner" to (currentSession.share as? MirrorSession.Share.Ended)?.endedOwner)
      } else emptyMap()
    }
    return currentSession.ownerToken?.let { payload + ("owner" to it) } ?: payload
  }

  private fun qualityAnswerPayload(answer: MirrorSession.MirrorQualityAnswer): Map<String, Any?> =
    mapOf(
      "field" to answer.field.key,
      "requested" to answer.requested,
      "applied" to answer.applied,
      "settings" to hostSettingsPayload(),
    )

  private fun hostSettingsPayload(): Map<String, Any?> {
    val settings = session.hostSettings ?: return mapOf("supported" to false)
    return mapOf(
      "supported" to true,
      "bitrate" to settings.bitrate,
      "maxFPS" to settings.maxFPS,
      "captureScale" to settings.captureScale,
      "stream" to settings.stream?.let {
        mapOf("width" to it.width, "height" to it.height, "fps" to it.fps, "mbps" to it.mbps)
      },
      "away" to settings.away?.let {
        mapOf(
          "homeBitrate" to it.homeBitrate,
          "awayBitrate" to it.awayBitrate,
          "thisConnectionAway" to it.thisConnectionAway,
          "awayRunning" to it.awayRunning,
        )
      },
      "pinnedBitrate" to session.qualityPinnedBitrate,
      "pinnedMaxFPS" to session.qualityPinnedMaxFPS,
      "pinnedCaptureScale" to session.qualityPinnedCaptureScale,
      "pendingBitrate" to session.qualityPendingBitrate,
      "pendingMaxFPS" to session.qualityPendingMaxFPS,
      "pendingCaptureScale" to session.qualityPendingCaptureScale,
      "presets" to settings.bitrateChoices(),
      "maxFPSChoices" to settings.maxFPSChoices(),
      "captureScaleChoices" to settings.captureScaleChoices(),
    )
  }

  private fun sharePayload(): Map<String, Any?> = when (val current = session.share) {
    is MirrorSession.Share.None -> mapOf("phase" to "none")
    is MirrorSession.Share.Starting -> mapOf("phase" to "starting", "target" to current.target)
    is MirrorSession.Share.SharingScreen -> buildMap<String, Any?> {
      put("phase", "sharing")
      put("target", "screen")
      current.displayId?.let { put("displayId", it) }
      put("picture", mapOf("width" to current.picture.width, "height" to current.picture.height))
    }
    is MirrorSession.Share.SharingWindow -> mapOf(
      "phase" to "sharing",
      "target" to "window",
      "app" to current.app,
      "title" to current.title,
      "picture" to mapOf("width" to current.picture.width, "height" to current.picture.height),
    )
    is MirrorSession.Share.Ended -> mapOf("phase" to "ended", "reason" to current.reason, "endedOwner" to current.endedOwner)
  }

  private fun sourcesPayload(): Map<String, Any?> {
    val sources = session.sources
    val screen = buildMap<String, Any?> {
      put("offered", sources.screenOffered)
      put("displays", sources.displays.map { mapOf("id" to it.id, "name" to it.name) })
      put("canControl", sources.canControl)
      sources.controlState?.let { state ->
        put("controlState", state)
        // A published state always has its sibling revision, never one alone.
        sources.controlRevision?.let { revision -> put("controlRevision", revision) }
      }
      put("controlKeyboard", sources.controlKeyboard)
      sources.controlHold?.let { put("controlHold", it) }
      sources.onlyDisplay?.let { put("onlyDisplay", it) }
      sources.mirrorAudio?.let { audio ->
        put("mirrorAudio", MirrorAudioWire.statusPayload(audio))
      }
      sources.spaces?.let { spaces ->
        put(
          "spaces",
          buildMap {
            put("revision", spaces.revision)
            put("current", spaces.current)
            put("ids", spaces.ids)
            if (spaces.consentSwitch) put("consentSwitch", 1)
          },
        )
        put("canSelectSpaces", sources.canSelectSpaces)
        sources.spacesOwnership?.let { put("spacesOwnership", it) }
      }
      sources.switchingSpace?.let { put("switchingSpace", it) }
      sources.displayId?.let { put("currentDisplayId", it) }
    }
    return buildMap {
      put("screen", screen)
      put(
        "window",
        buildMap<String, Any?> {
          val offer = sources.windowOffer
          put("offered", false)
          if (offer != null && session.ownerToken != null) {
            put(
              "offer",
              mapOf<String, Any>(
                "offerId" to offer.offerId,
                "phase" to "ready",
                "catalog" to "running",
                "page" to 0,
                "pageCount" to 1,
                "choices" to offer.choices.map {
                  mapOf<String, Any>("id" to it.id, "app" to it.app, "title" to it.title, "kind" to "window")
                },
              ),
            )
          } else if (sources.devicePicker && session.ownerToken != null) {
            put("devicePicker", true)
          }
        },
      )
      // Only a real advertised version crosses; absence stays absent.
      sources.deniedPermission?.let { put("deniedPermission", it) }
      sources.hostVersion?.let { put("hostVersion", it) }
      sources.unavailable?.let { put("unavailable", it) }
    }
  }
}

/**
 * A stop ends a Files send unless it is a config change: a rotation is not a
 * background, a pause (the shade, split screen) is not a stop.
 */
internal fun endsFilesSendOnStop(
  event: androidx.lifecycle.Lifecycle.Event,
  changingConfigurations: Boolean,
): Boolean = event == androidx.lifecycle.Lifecycle.Event.ON_STOP && !changingConfigurations
