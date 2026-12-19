package sill.android

import android.app.Activity
import android.app.AlertDialog
import android.app.KeyguardManager
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.text.InputType
import android.util.Log
import android.view.Gravity
import android.view.KeyEvent
import android.view.SurfaceHolder
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.WindowManager
import android.widget.ArrayAdapter
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.Switch
import android.widget.TextView
import android.window.OnBackInvokedDispatcher
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import sill.android.embedded.EmbeddedHub
import sill.android.embedded.NetworkPairQr
import sill.android.embedded.NetworkPairScanner
import sill.android.embedded.parseLanPairQr
import sill.android.embedded.resolveLanPairAddresses
import sill.protocol.AccountSnapshot
import sill.protocol.AppInfo
import sill.protocol.AppShareRoute
import sill.protocol.ClipboardClient
import sill.protocol.ClipboardWire
import sill.protocol.DesignTokens
import sill.protocol.FoldPosture
import sill.protocol.Goodbye
import sill.protocol.EmbeddedIds
import sill.protocol.HostScope
import sill.protocol.InlineField
import sill.protocol.Input
import sill.protocol.Json
import sill.protocol.LoopbackDial
import sill.protocol.NetAddress
import sill.protocol.NetPeer
import sill.protocol.OfficialLogin
import sill.protocol.Plan
import sill.protocol.QuitSharedApp
import sill.protocol.ApprovalCodec
import sill.protocol.ApprovalCompare
import sill.protocol.ApprovalNonceMemory
import sill.protocol.ApprovalOp
import sill.protocol.ApprovalPhone
import sill.protocol.Kind
import sill.protocol.MacMenuModel
import sill.protocol.MacMenus
import sill.protocol.MacTerminal
import sill.protocol.MenuPress
import sill.protocol.MenuRow
import sill.protocol.MenuUpdate
import sill.protocol.MicMessage
import sill.protocol.Modifiers
import sill.protocol.PairComparison
import sill.protocol.PairLink
import sill.protocol.PairResult
import sill.protocol.PairedMac
import sill.protocol.Pairing
import sill.protocol.PairingCode
import sill.protocol.PairingCompareCode
import sill.protocol.ParameterSets
import sill.protocol.PasteResult
import sill.protocol.Payloads
import sill.protocol.RecognitionTag
import sill.protocol.PickerPreviews
import sill.protocol.RecentSharedApp
import sill.protocol.SafeText
import sill.protocol.ScopedFit
import sill.protocol.ScopedFrameRate
import sill.protocol.ScopedMicrophoneSetup
import sill.protocol.ScreenSignInLink
import sill.protocol.Session
import sill.protocol.SessionCheck
import sill.protocol.SessionThumbnails
import sill.protocol.SessionListener
import sill.protocol.Shortcuts
import sill.protocol.Source
import sill.protocol.Target
import sill.protocol.Tls
import sill.protocol.ViewerModes
import sill.protocol.WindowChoice
import sill.protocol.WindowList
import sill.protocol.WindowPicker
import sill.protocol.MacDock
import java.io.IOException
import java.security.SecureRandom
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.Semaphore

/**
 * One activity, two screens: the Macs on this network (and the ones paired before), and the
 * stream. Everything that touches the network runs on [work]; the UI on the main thread.
 */
class MainActivity : Activity() {
    private lateinit var store: Store
    private lateinit var discovery: Discovery
    private val main = Handler(Looper.getMainLooper())
    private val work = Executors.newCachedThreadPool()

    // Connect screen. The column is filled from Surfaces.CHOOSER by ChooserScreen.
    internal val viewerAppearance by lazy { ViewerAppearance(this, ::renderList) }
    private lateinit var connectRoot: DiscoveryScaffold
    private var columnWidthPx = 0
    private var chooserStacked = false
    private var statusText: String? = null
    private var found: List<FoundMac> = emptyList()

    // Stream screen.
    private var streamView: StreamView? = null
    private var signIn: ScreenSignInHost? = null
    private var signInForeground = false
    private lateinit var fileTransfer: FileTransferHost
    private lateinit var galaxyUpdate: GalaxyUpdate
    private val decoder = VideoDecoder(main, onMirrorPresentationChanged = ::renderViewerMode) { w, h ->
        streamView?.setVideoSize(w, h)
    }

    // The session and what it has said.
    @Volatile private var session: Session? = null
    private val approvalNonces = ApprovalNonceMemory()
    private var approvalSheetOpen = false
    @Volatile private var macTerminalPane: MacTerminalPane? = null
    private val macTerminalKeys = mutableSetOf<Pair<Int, Int>>()
    private val keysDownInCurrentTerminal = mutableSetOf<Pair<Int, Int>>()
    private val sharedKeysRetiredForTerminal = mutableSetOf<Pair<Int, Int>>()
    /** The session a field draft may write, and the stamp baked into that draft. */
    private var fieldSession: Session? = null
    private var fieldStamp = 0L
    private var current: Connection? = null
    private var windowList: WindowList? = null
    /** True after this session's first viewport, which never asks the host to fit. */
    private var sessionLive = false
    /** The session [windowList] belongs to. A same-Mac switch can keep the previous list until the next one arrives. */
    private var listedSession: Session? = null
    /** Launch id from the list that first allowed a fit. A later list with another id is stale. */
    private var fitLaunch: String? = null
    private var fitSent = false
    private var virtualDesktopCustomWidth: Double? = null
    private var virtualDesktopCustomHeight: Double? = null
    private var virtualDesktopSent = false
    private var turnSent: Int? = null
    private var customSent = false
    private var customWidthSent: Double? = null
    private var customHeightSent: Double? = null
    private var fitPicture: ScopedFit.Picture? = null
    private var lastViewportWire: String? = null
    private var sessionMac: String? = null
    /** Show/Hide Trackpad during this session. Null until the person chooses, so a saved pad stays off for a shared window. */
    private var trackpadExplicit: Boolean? = null
    private val clipboard = ClipboardClient()
    private val menus = MacMenuModel()
    private var menuDialog: AlertDialog? = null
    private class DirectWindowAction(
        val owner: Session,
        val live: QuitSharedApp.Live,
        val foregroundEpoch: Int,
        val token: Int,
        val menuID: String,
        val quit: Boolean,
    ) {
        var timeout: Runnable? = null
    }
    @Volatile private var directWindowAction: DirectWindowAction? = null
    private var quitDialog: AlertDialog? = null
    private var disconnectDialog: AlertDialog? = null
    private var quitCapture: QuitSharedApp.Capture? = null
    private var quitRow: MenuRow? = null
    /** Bumped when the confirmation is retired, so its button cannot act on a later one. */
    private var quitRequest = 0
    @Volatile private var quitForegroundEpoch = 0
    private var pasteV: Runnable? = null
    @Volatile private var mic: MicUplink? = null
    private var micRow: MicConsentRow? = null
    private val audioDecoderName by lazy { EldAudioDecoder.supportedDecoder() }
    @Volatile private var audio: ScopedAudioOutput? = null
    private var soundCheckDialog: AlertDialog? = null
    private var soundCheckReply: ((Session, SessionCheck) -> Unit)? = null
    private var audioForeground = false
    private class MicPermission(
        val bound: Session,
        val uplink: MicUplink,
        val scope: MicScope?,
        val output: ScopedAudioOutput?,
        var approved: Boolean,
    ) {
        @Volatile var revoked = false

        fun matches(list: WindowList?): Boolean = !revoked &&
            (scope?.matches(bound, list) ?: MicScopes.unscoped(list))
    }
    @Volatile private var micPermission: MicPermission? = null
    private var micPermissionInFlight = false
    private var permissionsDialog: AlertDialog? = null
    private var permissionsRows: LinearLayout? = null
    private var guidedPermissions = emptyList<ViewerPermission>()
    private var permissionGuideRequest: ViewerPermission? = null
    private val voiceMicGate = Any()
    /** The live scoped consent (standalone or combined voice), bound to session, launch, window and grants. */
    @Volatile private var micScope: MicScope? = null
    private var micNonce = 0L
    private var foldWatch: FoldWatch? = null
    private val thumbnails = ConcurrentHashMap<Long, ByteArray>()
    private val tileReel = SessionThumbnails.Reel()
    private var tileEpoch = 0
    private val icons = ConcurrentHashMap<String, ByteArray>()
    /** The Mac's Dock for this session (kind 218, MacDockState.kt). Main thread only. */
    private val macDock = MacDockState<Bitmap> { png -> BitmapFactory.decodeByteArray(png, 0, png.size) }
    private var macDockWait: Runnable? = null
    /** What App Windows showed when its Dock open was sent: a newly shared window settles that open too. */
    private var macDockOpenedFrom: Source? = null
    /** The copy chooser. Dismissed on disconnect, a viewer-mode change and a lock. Cancel sends nothing. */
    private var macDockCopyDialog: AlertDialog? = null
    @Volatile private var apps: List<AppInfo> = emptyList()
    private var busy = false

    /** What the current or last session went to, for reconnecting. [nodeId] is an embedded peer, never a port. */
    private data class Connection(val target: Target, val name: String, val mac: PairedMac?, val nodeId: String? = null)

    private enum class Cover { NONE, AUTH }
    private enum class Probe { MATCH, MISS, NONE }
    private data class RouteLookup(val account: AccountSnapshot, val macIDs: Set<String>, val retry: Boolean)
    private data class PendingNetworkMac(val mac: PairedMac, val retry: Boolean, val sinceUptime: Long)

    private lateinit var hub: EmbeddedHub
    private var netSnap = AccountSnapshot("stopped", null, null, null, emptyList(), null, false)
    private var loginCancelled = false
    private var cover = Cover.NONE
    private var inForeground = false
    private var autoHold: Boolean
        get() = store.autoConnectHeld
        set(value) { store.autoConnectHeld = value }
    private var autoTried: String? = null
    private var pairTarget: String? = null
    private var armedQr: NetworkPairQr? = null
    private var armedNode: String? = null
    private var offerExpiry = 0L
    private var offerPrompted = false
    private var offerDialog: AlertDialog? = null
    /** The six digits sheet and the pairing connection it answers on. */
    private var compareSheet: Pair<PairComparison, AlertDialog>? = null
    private var addMacDialog: AlertDialog? = null
    private val expireOffer = Runnable {
        if (armedQr != null && System.currentTimeMillis() >= offerExpiry) {
            clearOffer()
            if (inForeground) setStatus("That pairing code expired. Scan it again.")
        }
    }
    private var heldBridge: String? = null

    private var reconnectAttempt = 0
    private var pictureQualityToken = 0
    private var reconnectRunnable: Runnable? = null
    @Volatile private var connectionGeneration = 0L
    private var connectPending = false
    private var routeLookup: RouteLookup? = null
    private val pendingBridges = ConcurrentHashMap.newKeySet<String>()
    private var userEnded = false
    private var activeViewerMode: ViewerMode? = null
    private var sawViewerModes = false
    private var viewerModeNote: String? = null
    private var pendingViewerMode: PendingViewerMode? = null
    private var pendingMirrorChange: PendingMirrorChange? = null
    private var pendingMirrorFocus: PendingMirrorFocus? = null
    private var pendingMirrorSpace: PendingMirrorSpace? = null
    private var pendingMirrorWorkspace: PendingMirrorWorkspace? = null
    private var closingMirrorOverview: Runnable? = null
    @Volatile private var mirrorGrant: MirrorGrant? = null
    private var automaticMirrorRearm: Pair<String?, String>? = null
    private var automaticMirrorControlBlocked = false
    private var viewerModeResume: Pair<PairedMac, ViewerMode>? = null
    private var startModeTerminal = false
    private val windowChoice = WindowChoice()
    private var pickerPreviewRequest: PickerPreviewRequest? = null
    private var pickerPreviews: PickerPreviews.Catalog? = null
    private val choiceDialog by lazy { WindowChoiceDialog(this, ::pickerDialogWorkspace) }
    private var chooserOpen = false
    /** Denial cooldown retry. [QueuedPickerRefresh.showPreviews] is the ask that was waiting. */
    private var queuedPickerRefresh: QueuedPickerRefresh? = null
    /** All Apps tab. A new session starts on Running. */
    private var catalogInstalled = false
    private var catalogSession: Session? = null
    /** Background pauses fresh lookups so a late list cannot land as a tap. */
    private var pickerPaused = false
    /** Offer already opened on its own because it was the only target. */
    private var switchRetry: Runnable? = null
    private val pickerClock = Runnable { onPickerClock() }
    private var resumeOnStart = false
    private var backgroundHoldSince = 0L
    private var resumeGraceUntil = 0L
    private var resumeOverlayClear: Runnable? = null
    private var backgroundHoldTimeout: Runnable? = null
    private var deferredNetworkStart: Runnable? = null
    private var pendingNetworkMac: PendingNetworkMac? = null
    private var pendingNetworkDeadline: Runnable? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    private var stopped = false
    /** A session to make again once its Mac registers anew (Sill relaunched: a fresh tag). */
    private var waitingFor: Connection? = null
    private var waitingTag: String? = null
    private var lookingSince = 0L
    private val debuggable get() = (applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE) != 0

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        store = Store(this)
        galaxyUpdate = GalaxyUpdate(this, main, current = { session },
            ready = {
                val bound = session
                bound != null && !bound.isEnded && bound.target.pin != null && !bound.target.plain &&
                    inForeground && !stopped && listedSession === bound && windowList?.locked != true &&
                    windowList?.offConsole != true && getSystemService(KeyguardManager::class.java)?.isKeyguardLocked != true
            }, tell = ::tell, discard = { id -> if (::fileTransfer.isInitialized) fileTransfer.cancelUpdate(id) },
            receiving = { id -> ::fileTransfer.isInitialized && fileTransfer.receiving(id) },
            dialogPane = ::dialogWorkspace, onProgressChanged = ::refreshTransferBanner)
        fileTransfer = FileTransferHost(
            this,
            main,
            requestSaveCode = REQUEST_SAVE_FILE,
            savedInstanceState = savedInstanceState,
            macName = { current?.name ?: windowList?.macName ?: "The Mac" },
            isForeground = { inForeground && !stopped },
            isLocked = {
                windowList?.locked == true ||
                    getSystemService(KeyguardManager::class.java)?.isKeyguardLocked == true
            },
            tell = ::tell,
            acceptsUpdate = galaxyUpdate::accepts,
            receivedUpdate = galaxyUpdate::received,
            updateOwns = galaxyUpdate::owns,
            updateVersion = galaxyUpdate::downloadVersion,
            onProgressChanged = ::refreshTransferBanner,
            dialogPane = ::dialogWorkspace,
            canDock = { streamView != null },
        )
        hub = EmbeddedHub.get(this)
        hub.attach(this, ::onAccount, ::openLogin)
        discovery = Discovery(this) { macs ->
            found = macs
            if (hasNearbyPairedMac()) cancelDeferredNetworkStart()
            renderList()
            reconnectIfRegistered()
            scheduleReconnect()
        }
        buildConnectScreen()
        setContentView(connectRoot)
        work.execute {
            store.identity
            for (mac in store.pairedMacs()) {
                val host = mac.lastHost
                if (host != null && !NetAddress.allowsDirect(host)) {
                    mac.lastHost = null
                    mac.lastPort = null
                    store.save(mac)
                }
            }
        }
        if (Build.VERSION.SDK_INT >= 33) {
            onBackInvokedDispatcher.registerOnBackInvokedCallback(OnBackInvokedDispatcher.PRIORITY_DEFAULT) { back() }
        }
        handleLink(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleLink(intent)
    }

    override fun onResume() {
        super.onResume()
        session?.setViewerModeForeground(true)
        session?.let { bound -> bound.windowList?.let { decoder.onWindowList(bound, it) } }
        decoder.setForeground(true)
        streamView?.setFieldForeground(true)
        signInForeground = true
        macTerminalPane?.setInputForeground(pendingViewerMode == null)
        syncSignIn()
        syncMacTerminal()
        inForeground = true
        if (automaticMirrorRearm != null) automaticMirrorControlBlocked = false
        session?.takeIf { listedSession === it }?.let { windowList?.let(::syncViewerMode) }
        galaxyUpdate.onResume()
        fileTransfer.onResume()
        audioForeground = true
        audio?.setForeground(true)
        val returning = cover
        cover = Cover.NONE
        mic?.setInForeground(true)
        finishMicPermission()
        renderMic()
        refreshPermissionGuide()
        if (streamView == null) renderList()
        if (netSnap.state != "stopped" || returning == Cover.AUTH || !isOnWifi() || current?.nodeId != null) {
            hub.pollNow()
        }
        if (returning == Cover.AUTH) hub.browserReturned()
        tryRedeem()
        resumeEmbeddedIfReady()
        considerAuto()
        pickerPaused = false
        if (streamView != null) {
            val now = SystemClock.uptimeMillis()
            syncPickerChrome()
            syncPickerSurface(now)
            maybeRequestCatalog(now)
        }
        restoreMacTerminal()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) restoreMacTerminal()
    }

    @Deprecated("Scanner result")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQUEST_SAVE_FILE) {
            fileTransfer.onSavePickerResult(resultCode, data?.data)
            return
        }
        if (requestCode == REQUEST_LAN_PAIR) {
            if (resultCode != RESULT_OK) return
            val link = NetworkPairScanner.takeLanResult(data) ?: return
            addMacDialog?.dismiss()
            addMacDialog = null
            pairLanLink(link)
            return
        }
        if (requestCode != REQUEST_NETWORK_PAIR) return
        cover = Cover.NONE
        if (resultCode != RESULT_OK) {
            clearOffer()
            return
        }
        val qr = NetworkPairScanner.takeResult(data)
        if (qr == null) return
        val selected = pairTarget
        if (selected == null || qr.nodeID != selected) {
            qr.close()
            setStatus("That code is for a different Mac.")
            return
        }
        // In memory only. The node was stopped with this activity; dial after it is running again.
        holdOffer(qr, selected)
        tryRedeem()
    }

    override fun onPause() {
        streamView?.stopGestures()
        val list = windowList
        val automaticChange = pendingMirrorChange?.takeIf {
            activeViewerMode == ViewerMode.MIRROR && pendingViewerMode == null &&
                it.bound === session && it.offer.mirror?.automaticControl == true
        }
        val rearm = automaticChange?.let { it.before.launchID to it.display }
            ?: if (isViewerMirror(list) && list?.viewerModes?.mirror?.automaticControl == true &&
                pendingViewerMode == null && pendingMirrorChange == null) {
                MirrorCapture.from(list)?.let { it.launchID to it.display }
            } else null
        session?.setViewerModeForeground(false)
        clearMirrorControl(resetAutomatic = false, keepDisplayChange = automaticChange != null)
        automaticMirrorRearm = rearm
        renderViewerMode()
        soundCheckDialog?.dismiss()
        quitForegroundEpoch++
        dismissQuitConfirm()
        val terminal = macTerminalPane
        if (terminal?.persistent == true) terminal.setInputForeground(false) else closeMacTerminal()
        decoder.setForeground(false)
        pausePicker()
        signInForeground = false
        signIn?.clear(ScreenSignInLink.Cause.FOREGROUND)
        syncSignIn()
        galaxyUpdate.onBackground()
        fileTransfer.onBackground()
        audioForeground = false
        audio?.setForeground(false)
        // Background and lock end consent. Returning never resumes recording by itself.
        revokeMicConsent()
        mic?.setInForeground(false)
        streamView?.setFieldForeground(false)
        streamView?.dismissTerminalKeyboard()
        super.onPause()
    }

    private fun cancelBackgroundHold() {
        backgroundHoldTimeout?.let { main.removeCallbacks(it) }
        backgroundHoldTimeout = null
        resumeOverlayClear?.let { main.removeCallbacks(it) }
        resumeOverlayClear = null
        backgroundHoldSince = 0L
    }

    private fun isOnWifi(): Boolean {
        val cm = getSystemService(ConnectivityManager::class.java) ?: return false
        val caps = cm.getNetworkCapabilities(cm.activeNetwork) ?: return false
        return caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
    }

    private fun nearbyRoute(mac: PairedMac): FoundMac? =
        if (isOnWifi()) found.firstOrNull { matchPaired(it, listOf(mac)) != null } else null

    private fun localReconnectTarget(c: Connection, first: Boolean): Target? {
        val mac = c.mac ?: return null
        nearbyRoute(mac)?.let { return Target(it.host, it.port, mac.fingerprint) }
        // Discovery may still be restarting. Try the last verified LAN address once on Wi-Fi.
        if (c.nodeId == null || !first || !isOnWifi()) return null
        val host = mac.lastHost?.takeIf { NetAddress.allowsDirect(it) } ?: return null
        return Target(host, mac.lastPort ?: 7455, mac.fingerprint)
    }

    private fun hasNearbyPairedMac(): Boolean {
        val paired = store.pairedMacs()
        return found.any { matchPaired(it, paired) != null }
    }

    private fun cancelDeferredNetworkStart() {
        deferredNetworkStart?.let { main.removeCallbacks(it) }
        deferredNetworkStart = null
    }

    /**
     * Keep Tailscale/AppShare Network off on launch while on Wi-Fi so direct LAN discovery is
     * used first. If no nearby paired Mac is detected on Wi-Fi within 3.5 s (or if the phone is
     * on cellular / resuming a Tailscale session / signing in), bring Tailscale up as an option.
     */
    private fun startNetworkIfNeeded(immediate: Boolean = false) {
        cancelDeferredNetworkStart()
        val needsNow = immediate || !isOnWifi() || current?.nodeId != null || armedQr != null ||
            cover == Cover.AUTH || netSnap.state != "stopped"
        if (needsNow) {
            hub.foreground()
            return
        }
        if (hasNearbyPairedMac()) return
        val check = Runnable {
            deferredNetworkStart = null
            if (!inForeground || stopped || session != null || connectPending) return@Runnable
            if (!hasNearbyPairedMac()) hub.foreground()
        }
        deferredNetworkStart = check
        main.postDelayed(check, 3_500L)
    }

    private fun registerNetworkCallback() {
        if (networkCallback != null) return
        val cm = getSystemService(ConnectivityManager::class.java) ?: return
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onCapabilitiesChanged(network: android.net.Network, caps: NetworkCapabilities) {
                val wifi = caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                    caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
                if (!wifi) {
                    main.post {
                        if (inForeground && !stopped && session == null && !connectPending &&
                            netSnap.state == "stopped" && hub.isAccountEnabled()) {
                            startNetworkIfNeeded(immediate = true)
                        }
                    }
                }
            }
            override fun onLost(network: android.net.Network) {
                main.post {
                    if (inForeground && !stopped && session == null && !connectPending &&
                        !isOnWifi() && netSnap.state == "stopped" && hub.isAccountEnabled()) {
                        startNetworkIfNeeded(immediate = true)
                    }
                }
            }
        }
        try {
            cm.registerDefaultNetworkCallback(cb)
            networkCallback = cb
        } catch (_: Exception) {}
    }

    private fun unregisterNetworkCallback() {
        val cb = networkCallback ?: return
        networkCallback = null
        try {
            getSystemService(ConnectivityManager::class.java)?.unregisterNetworkCallback(cb)
        } catch (_: Exception) {}
    }

    override fun onStart() {
        super.onStart()
        val hadBackgroundHold = backgroundHoldSince > 0L
        val heldFor = if (hadBackgroundHold) SystemClock.elapsedRealtime() - backgroundHoldSince else 0L
        val holdValid = hadBackgroundHold && heldFor < BACKGROUND_HOLD_MS
        cancelBackgroundHold()
        stopped = false
        inForeground = true
        lookingSince = System.currentTimeMillis()
        main.postDelayed({ renderList() }, 3500)
        discovery.start()
        registerNetworkCallback()
        startNetworkIfNeeded()
        val live = session
        if (hadBackgroundHold && !holdValid) {
            resumeOnStart = false
            resumeGraceUntil = 0L
            if (live != null || connectPending) endSession(byUser = false, quiet = true, notifyHost = true)
        } else if (live != null && !live.isEnded) {
            resumeOnStart = false
            if (hadBackgroundHold) {
                resumeGraceUntil = SystemClock.elapsedRealtime() + 8_000L
                live.setBackgroundPaused(false)
                live.sendGoodbye("foreground")
                if (audio == null) attachAudio(live)
            }
            decoder.setForeground(true)
            streamView?.setFieldForeground(true)
            live.requestKeyframe { session === live && !live.isEnded }
            publishViewport()
        } else if (resumeOnStart) {
            resumeOnStart = false
            if (holdValid || heldFor == 0L) {
                if (hadBackgroundHold) resumeGraceUntil = SystemClock.elapsedRealtime() + 8_000L
                current?.let { c ->
                    if (c.nodeId == null) {
                        resumeLan(c, restartIfMissing = false)
                    } else if (!autoHold) {
                        userEnded = false
                        reconnectAttempt = maxOf(1, reconnectAttempt)
                    }
                }
            }
        }
        scheduleReconnect()
        tryRedeem()
    }

    override fun onStop() {
        super.onStop()
        closeMacTerminal()
        micPermission = null
        discovery.stop()
        found = emptyList()
        if (isChangingConfigurations) return
        inForeground = false
        if (cover == Cover.AUTH) {
            // Browser sign-in only. The QR scanner is a normal stop: Home from it must not leave the node up.
            mic?.setInForeground(false)
            return
        }
        stopped = true
        unregisterNetworkCallback()
        cancelDeferredNetworkStart()
        clearPendingNetwork()
        clearOffer()
        if ((session != null || connectPending) && !userEnded) {
            // Keep the shared app held for 5 minutes while the user switches to another Android app,
            // pausing live video/mic/audio/input immediately. Pause liveness timeout before Android's
            // cgroup freezer freezes this process, and tell the Mac to pause capture.
            session?.setBackgroundPaused(true)
            replaceTileStream()
            session?.sendGoodbye("background")
            decoder.setForeground(false)
            streamView?.setFieldForeground(false)
            mic?.setInForeground(false)
            detachAudio()
            releaseSignIn(ScreenSignInLink.Cause.FOREGROUND)
            resumeOnStart = routeLookup == null
            backgroundHoldSince = SystemClock.elapsedRealtime()
            cancelReconnect()
            backgroundHoldTimeout?.let { main.removeCallbacks(it) }
            val timeout = Runnable {
                backgroundHoldTimeout = null
                if (!inForeground && !userEnded) {
                    resumeOnStart = false
                    backgroundHoldSince = 0L
                    endSession(byUser = false, quiet = true, notifyHost = true)
                    hub.background()
                    if (netSnap.failure != "logout-state") netSnap = netSnap.copy(state = "stopped", peers = emptyList())
                }
            }
            backgroundHoldTimeout = timeout
            main.postDelayed(timeout, BACKGROUND_HOLD_MS)
            return
        }
        cancelBackgroundHold()
        cancelReconnect()
        hub.background()
        if (netSnap.failure != "logout-state") netSnap = netSnap.copy(state = "stopped", peers = emptyList())
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        if (::fileTransfer.isInitialized) fileTransfer.onSaveInstanceState(outState)
    }

    override fun onDestroy() {
        closeMacTerminal()
        permissionsDialog?.dismiss()
        cancelBackgroundHold()
        decoder.setForeground(false)
        signInForeground = false
        signIn?.clear(ScreenSignInLink.Cause.FOREGROUND)
        invalidateConnection()
        detachAudio()
        if (::galaxyUpdate.isInitialized) galaxyUpdate.shutdown()
        if (::fileTransfer.isInitialized) fileTransfer.shutdown()
        main.removeCallbacks(dockNoticeExpiry)
        dockNotice = null
        if (!isChangingConfigurations) {
            clearOffer()
            releaseBridge()
            foldWatch?.stop()
            foldWatch = null
            stopMic()
            stopWindowSwitch()
            session?.close()
            decoder.shutdown()
            work.shutdownNow()
        }
        if (::discovery.isInitialized) discovery.close()
        hub.detach(this)
        super.onDestroy()
    }

    @Suppress("DEPRECATION")
    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQUEST_PERMISSION_GUIDE) {
            val permission = ViewerPermission.entries.firstOrNull { it.platformName == permissions.firstOrNull() }
            grantResults.firstOrNull()?.let { permission?.recordResult(this, it == PackageManager.PERMISSION_GRANTED) }
            permissionGuideRequest = null
            refreshPermissionGuide()
            if (streamView == null) renderList()
            return
        }
        if (requestCode == MicUplink.PERMISSION_REQUEST) {
            micPermissionInFlight = false
            grantResults.firstOrNull()?.let { ViewerPermission.MICROPHONE.recordResult(this, it == PackageManager.PERMISSION_GRANTED) }
            val pending = micPermission ?: return renderMic()
            if (grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED) {
                pending.approved = true
                finishMicPermission()
            } else {
                micPermission = null
                if (grantResults.isNotEmpty() && session === pending.bound && pending.matches(windowList)) {
                    showPermissionGuide(listOf(ViewerPermission.MICROPHONE))
                }
            }
            renderMic()
        }
    }

    // Android 11 and 12 only: from 13 the OnBackInvokedCallback registered in onCreate takes Back,
    // and this is never called.
    @Suppress("DEPRECATION")
    @android.annotation.SuppressLint("GestureBackNavigation")
    @Deprecated("Below Android 13")
    override fun onBackPressed() = back()

    private fun back() {
        if (signIn?.isOpen == true) {
            signIn?.clear(ScreenSignInLink.Cause.CANCEL)
            syncSignIn()
            return
        }
        macTerminalPane?.let {
            if (!it.hideKeyboard()) streamView?.showViewerModeOptions()
            return
        }
        if (streamView?.dismissScopedSlider() == true ||
            streamView?.dismissMirrorKeyboard(byPerson = true) == true || streamView?.dismissInlineKeyboard() == true ||
            streamView?.dismissTerminalKeyboard() == true ||
            streamView?.dismissScopedKeyboard(manual = true) == true ||
            streamView?.dismissComposer() == true || choiceDialog.navigateBack()) return
        if (streamView != null) confirmDisconnect() else finish()
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (streamView?.viewerModeLandingVisible == true) return super.dispatchKeyEvent(event)
        if (pendingViewerMode != null && event.keyCode != KeyEvent.KEYCODE_BACK && !event.isSystem) return true
        if (macTerminalPane != null && event.isSystem && event.keyCode != KeyEvent.KEYCODE_BACK) {
            return super.dispatchKeyEvent(event)
        }
        if (event.keyCode != KeyEvent.KEYCODE_BACK) {
            val key = event.deviceId to event.keyCode
            if (event.action == KeyEvent.ACTION_DOWN && event.repeatCount == 0) {
                macTerminalKeys.remove(key)
                sharedKeysRetiredForTerminal.remove(key)
            }
            if (key in sharedKeysRetiredForTerminal) {
                if (event.action == KeyEvent.ACTION_UP) sharedKeysRetiredForTerminal.remove(key)
                return true
            }
            macTerminalPane?.let { pane ->
                if (event.action == KeyEvent.ACTION_UP) {
                    macTerminalKeys.remove(key)
                    keysDownInCurrentTerminal.remove(key)
                    return true
                }
                if (event.action == KeyEvent.ACTION_DOWN && event.repeatCount == 0) {
                    macTerminalKeys.add(key)
                    keysDownInCurrentTerminal.add(key)
                }
                if (key in keysDownInCurrentTerminal) pane.hardwareKey(event)
                return true
            }
            // Closing the pane does not turn key releases or repeats into shared-app input.
            if (key in macTerminalKeys) {
                if (event.action == KeyEvent.ACTION_UP) macTerminalKeys.remove(key)
                return true
            }
        }
        // A hardware keyboard while streaming goes to the Mac (Back stays Android's).
        // A focused chooser search field, like sign-in, keeps those keys on this phone.
        val sv = streamView
        if (signIn?.isOpen == true || choiceDialog.searchFocused()) return super.dispatchKeyEvent(event)
        if (sv?.mirrorViewerInputSuspended == true) return super.dispatchKeyEvent(event)
        if (sv != null && event.keyCode != KeyEvent.KEYCODE_BACK && event.device?.isVirtual == false &&
            event.source and android.view.InputDevice.SOURCE_KEYBOARD == android.view.InputDevice.SOURCE_KEYBOARD &&
            sv.hardwareKey(event)) return true
        return super.dispatchKeyEvent(event)
    }

    // ---------------------------------------------------------------- Connect screen

    private fun buildConnectScreen() {
        connectRoot = DiscoveryScaffold(this)
        connectRoot.onConfigured = { renderList() }
        connectRoot.onPlaced = onPlaced@{ placement ->
            val stacked = stackActions(placement.columnWidth)
            if (placement.columnWidth == columnWidthPx && stacked == chooserStacked) return@onPlaced
            columnWidthPx = placement.columnWidth
            chooserStacked = stacked
            renderList()
        }
        if (lookingSince == 0L) lookingSince = System.currentTimeMillis()
        renderList()
    }

    @Composable
    internal fun SettingsAppearance() {
        SettingsTheme(viewerAppearance)
        var tiles by remember { mutableStateOf(tilesShown()) }
        SettingsToggle("Show Macs as tiles", tiles) { checked ->
            setTilesShown(checked)
            tiles = checked
        }
    }

    internal fun settingsNetwork() = if (::connectRoot.isInitialized) chooserModel() else null

    private fun renderList() {
        if (!::connectRoot.isInitialized) return
        val density = resources.displayMetrics.density
        val widthPx = if (columnWidthPx > 0) columnWidthPx else {
            DiscoveryStyle.column(resources.displayMetrics.widthPixels, density).first
        }
        chooserStacked = stackActions(widthPx)
        connectRoot.applyAppearance()
        val appearanceRows = viewerAppearance.rows
        if (appearanceRows.parent == null) {
            connectRoot.column.addView(appearanceRows)
        }
        viewerAppearance.restyle()
        ChooserScreen.populate(
            connectRoot.column,
            connectRoot.footer,
            chooserModel(),
            widthPx,
            density,
            resources.configuration.fontScale,
            chooserStacked,
            appearanceRows,
        )
    }

    private fun chooserModel(): ChooserModel {
        val paired = store.pairedMacs()
        val signedInStandby = netSnap.state == "stopped" && hub.isAccountEnabled()
        val face = ChooserContract.networkFace(netSnap, cover == Cover.AUTH, loginCancelled, signedInStandby = signedInStandby)
        val caps = face.caps.toMutableSet()
        val showNetworkPeers = "networkRunning" in caps && netSnap.state == "running"
        val onlinePeers = if (showNetworkPeers) netSnap.peers.filter { it.online && EmbeddedIds.isStable(it.id) }
            else emptyList()
        val onlinePeerIDs = onlinePeers.map { it.id }.toSet()
        val nearbyPaired = HashSet<String>()
        val listed = found.filter { it.door != Door.PLAIN || debuggable }
        val macs = ArrayList<ChooserEntry>()
        for (m in listed) {
            val mac = matchPaired(m, paired)
            mac?.let { nearbyPaired.add(it.macID) }
            val detail = when {
                m.door == Door.PLAIN -> "Plain (test host)"
                mac != null -> "Paired"
                else -> "Not paired"
            }
            macs.add(ChooserEntry(
                title = m.serviceName,
                detail = detail,
                onTap = { if (!busy) tapFound(m) },
                onForget = mac?.let { saved -> { confirmForget(saved) } },
            ))
        }
        for (mac in paired) {
            if (mac.macID in nearbyPaired) continue
            val onlineNode = mac.nodeID?.takeIf { it in onlinePeerIDs }
            val unavailable = onlineNode == null && mac.lastHost == null && mac.nodeID != null
            macs.add(ChooserEntry(
                title = mac.name,
                detail = when {
                    onlineNode != null -> "Paired \u00b7 Tailscale"
                    unavailable -> "Paired \u00b7 Unavailable"
                    else -> "Paired"
                },
                available = !unavailable,
                onTap = {
                    if (!busy) {
                        // Prefer direct Wi-Fi first via tapPaired (which falls back to Tailscale if
                        // no direct Wi-Fi path is reachable or when on cellular).
                        tapPaired(mac)
                    }
                },
                onForget = { confirmForget(mac) },
            ))
        }
        if (macs.isNotEmpty()) caps.add("macs")
        if (connectPending && (routeLookup != null || current?.nodeId != null)) caps.add("embeddedConnecting")
        val status = statusText ?: discovery.failed
        if (!status.isNullOrEmpty()) caps.add("statusLine")
        val waited = lookingSince > 0L && System.currentTimeMillis() - lookingSince > 3000
        if (macs.isEmpty() && waited) caps.add("nearbyHint")
        val peers = ArrayList<ChooserEntry>()
        if (showNetworkPeers) {
            val canCheckSaved = unlinkedPairings(paired).isNotEmpty()
            for (peer in onlinePeers) {
                if (paired.any { it.nodeID == peer.id }) continue
                peers.add(ChooserEntry(
                    title = peer.name.ifBlank { "Mac" },
                    detail = if (canCheckSaved) "Check saved pairing" else "Pair this Mac",
                    accessory = if (canCheckSaved) Accessory.CHEVRON else Accessory.PLUS,
                    onTap = {
                        if (busy) return@ChooserEntry
                        if (armedNode != null && armedNode != peer.id) clearOffer()
                        pairTarget = peer.id
                        tapUnlinkedPeer(peer)
                    },
                ))
            }
            if (onlinePeers.isEmpty()) caps.add("networkPeersEmpty")
            if (peers.isNotEmpty()) caps.add("networkPeers")
        }
        val permissions = viewerPermissions()
        val needsPermissions = permissions.any { it.action(this) != PermissionAction.ALLOWED }
        if (needsPermissions) caps.add("permissionSetup")
        BuildInfo.version(this)
        return ChooserModel(
            caps = caps,
            status = status ?: "",
            nearbySearch = discovery.nearbySearch,
            networkStatus = face.status,
            networkAccount = face.account,
            macs = macs,
            peers = peers,
            tiles = tilesShown(),
            versionName = BuildInfo.VERSION,
            versionCode = BuildInfo.BUILD,
            onSignIn = { if (!busy) requestNetworkLogin() },
            onSignOut = { if (!busy) confirmSignOut() },
            networkConnectLabel = if (signedInStandby) "Connect" else null,
            onConnectNetwork = if (signedInStandby) {
                {
                    if (!busy) {
                        autoHold = false
                        autoTried = null
                        startNetworkIfNeeded(immediate = true)
                    }
                }
            } else null,
            onCancelConnection = { if (connectPending) endSession(byUser = true) },
            onCancelAuth = {
                cover = Cover.NONE
                hub.browserReturned()
            },
            onSearchNearby = discovery::searchNearby,
            onAddMac = { showAddMac() },
            onToggleStyle = { setTilesShown(!tilesShown()) },
            onPermissions = if (needsPermissions) { { if (!busy) showPermissionGuide(permissions) } } else null,
        )
    }

    private fun viewerPermissions(): List<ViewerPermission> = ViewerPermission.entries.filter {
        it != ViewerPermission.CAMERA || packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA)
    }

    private fun showPermissionGuide(permissions: List<ViewerPermission>) {
        if (isFinishing || isDestroyed) return
        permissionsDialog?.dismiss()
        val rows = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            val pad = dp(DesignTokens.Layout.GUTTER_DP)
            setPadding(pad, 0, pad, pad)
        }
        permissionsRows = rows
        guidedPermissions = permissions
        val dialog = AlertDialog.Builder(this)
            .setTitle("App permissions")
            .setView(ScrollView(this).apply { addView(rows) })
            .setNegativeButton("Done", null)
            .create()
        permissionsDialog = dialog
        dialog.setOnDismissListener {
            if (permissionsDialog === dialog) {
                permissionsDialog = null
                permissionsRows = null
                guidedPermissions = emptyList()
            }
        }
        refreshPermissionGuide()
        GalaxyChrome.show(dialog, sheet = true, anchor = window.decorView, workspace = ::dialogWorkspace)
    }

    private fun refreshPermissionGuide() {
        val rows = permissionsRows ?: return
        rows.removeAllViews()
        for (permission in guidedPermissions) {
            val action = permission.action(this)
            val title = TextView(this).apply {
                DiscoveryStyle.styleBody(this)
                text = if (action == PermissionAction.ALLOWED) "${permission.title} · Allowed" else permission.title
                isAccessibilityHeading = true
            }
            rows.addView(title, lp(top = DesignTokens.Space.MD_DP))
            rows.addView(TextView(this).apply {
                DiscoveryStyle.styleBody(this)
                text = if (action == PermissionAction.SETTINGS) {
                    "${permission.reason} In Settings, choose Permissions → ${permission.title}."
                } else permission.reason
            })
            action.button?.let { label ->
                rows.addView(sheetButton(label, primary = false) {
                    if (permissionGuideRequest != null || micPermissionInFlight) return@sheetButton
                    when (permission.action(this)) {
                        PermissionAction.ALLOWED -> refreshPermissionGuide()
                        PermissionAction.SETTINGS -> openPermissionSettings()
                        PermissionAction.REQUEST -> {
                            permissionGuideRequest = permission
                            requestPermissions(arrayOf(permission.platformName), REQUEST_PERMISSION_GUIDE)
                        }
                    }
                }.apply { contentDescription = "$label ${permission.title}" }, lp(top = DesignTokens.Space.XS_DP))
            }
        }
    }

    private fun tilesShown(): Boolean =
        getSharedPreferences("sill", MODE_PRIVATE).getString("connectionStyle", "list") == "tiles"

    private fun setTilesShown(tiles: Boolean) {
        getSharedPreferences("sill", MODE_PRIVATE).edit()
            .putString("connectionStyle", if (tiles) "tiles" else "list")
            .apply()
        renderList()
    }

    /** The iPad card: one scan of the Mac's LAN code, Enter Code Instead, and Cancel. */
    private fun showAddMac() = showAddMac(typed = false)

    private fun showAddMac(typed: Boolean) {
        addMacDialog?.dismiss()
        val box = LinearLayout(this)
        box.orientation = LinearLayout.VERTICAL
        val pad = dp(DesignTokens.Layout.GUTTER_DP)
        box.setPadding(pad, pad, pad, pad)
        box.addView(sheetMark(if (typed) ViewerGlyph.KEYBOARD else ViewerGlyph.WINDOW))
        val words = TextView(this)
        words.text = if (typed) DiscoveryStyle.Copy.TYPE_PROMPT else DiscoveryStyle.Copy.SCAN_PROMPT
        DiscoveryStyle.styleBody(words)
        box.addView(words, lp(top = DesignTokens.Space.SM_DP))
        lateinit var dialog: AlertDialog
        if (!typed) {
            val scan = sheetButton(DiscoveryStyle.Copy.SCAN_THE_CODE, primary = true) {
                if (inForeground) startActivityForResult(NetworkPairScanner.lanIntent(this), REQUEST_LAN_PAIR)
            }
            val type = groupButton(DiscoveryStyle.Copy.ENTER_INSTEAD, ButtonHierarchy.SECONDARY) { showAddMac(typed = true) }
            val cancel = groupButton("Cancel", ButtonHierarchy.SECONDARY) { dialog.dismiss() }
            box.addView(scan, lp(top = DesignTokens.Space.MD_DP))
            box.addView(buttonGroup(type, cancel), lp(top = DesignTokens.Space.SM_DP))
        } else {
            val address = EditText(this)
            address.hint = "Local IP address or .local name"
            address.contentDescription = "Address"
            address.inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
            DiscoveryStyle.styleField(address)
            val codeField = EditText(this)
            val (codeEntry, codeRows) = pairCodeEntry(codeField)
            box.addView(inputLabel("Address"), lp(top = DesignTokens.Space.MD_DP))
            box.addView(address, lp(top = DesignTokens.Space.XS_DP))
            box.addView(inputLabel("Pairing code"), lp(top = DesignTokens.Space.MD_DP))
            box.addView(codeEntry, lp(top = DesignTokens.Space.XS_DP))
            val pair = actionButton(DiscoveryStyle.Copy.PAIR, primary = true) {}
            GalaxyStyles.button(pair, ButtonHierarchy.PRIMARY, ButtonSize.LG, fullWidth = true)
            val scanInstead = groupButton(DiscoveryStyle.Copy.SCAN_INSTEAD, ButtonHierarchy.SECONDARY) { showAddMac(typed = false) }
            val cancel = groupButton("Cancel", ButtonHierarchy.SECONDARY) { dialog.dismiss() }
            box.addView(buttonGroup(scanInstead, cancel, pair), lp(top = DesignTokens.Space.MD_DP))
            pair.setOnClickListener {
                if (busy) return@setOnClickListener
                val raw = address.text.toString().trim()
                if (raw.startsWith("appshare://", ignoreCase = true)) {
                    val link = parseLanPairQr(raw)
                    if (link == null) {
                        address.error = "That pairing link isn't valid."
                        return@setOnClickListener
                    }
                    dialog.dismiss()
                    pairLanLink(link)
                    return@setOnClickListener
                }
                val (code, _) = PairingCode.check(codeField.text.toString())
                if (code == null) {
                    codeRows.render(phase = CodePhase.Error("The code has 6 digits."))
                    codeRows.shake()
                    return@setOnClickListener
                }
                val endpoint = typedLanEndpoint(raw) ?: run {
                    address.error = DiscoveryStyle.Copy.LOCAL_ONLY
                    return@setOnClickListener
                }
                dialog.dismiss()
                pairTypedLan(endpoint, code)
            }
            codeField.setOnEditorActionListener { _, _, _ -> pair.performClick(); true }
        }
        dialog = AlertDialog.Builder(this)
            .setTitle(DiscoveryStyle.Copy.ADD_MAC)
            .setView(ScrollView(this).apply { addView(box) })
            .create()
        dialog.setOnDismissListener { if (addMacDialog === dialog) addMacDialog = null }
        addMacDialog = dialog
        GalaxyChrome.show(dialog, sheet = true, anchor = window.decorView, workspace = ::dialogWorkspace, keyboardInput = typed)
    }

    /** Decorative featured icon for a pairing sheet. The title carries the words. */
    private fun sheetMark(glyph: ViewerGlyph): View =
        GalaxyStyles.featuredIcon(
            this,
            ViewerIcon(glyph, dp(DesignTokens.Component.FeaturedIcon.GLYPH_MD_DP)),
            GalaxyStyles.FeaturedSize.MD,
            brand = true,
        )

    /** Visible label above a field. The field keeps the spoken name. */
    private fun inputLabel(text: String): TextView = TextView(this).apply {
        this.text = text
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        GalaxyType.CALLOUT.style(this)
        setTextColor(DesignTokens.Text.SECONDARY)
    }

    /** Equal-width button group. The last button is the trailing action. */
    private fun buttonGroup(vararg buttons: Button): LinearLayout {
        val row = LinearLayout(this)
        row.orientation = LinearLayout.HORIZONTAL
        buttons.forEachIndexed { index, button ->
            row.addView(button, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                if (index > 0) marginStart = dp(DesignTokens.Space.SM_DP)
            })
        }
        return row
    }

    private fun groupButton(label: String, hierarchy: ButtonHierarchy, onTap: () -> Unit): Button {
        val button = Button(this)
        button.text = label
        button.contentDescription = label
        GalaxyStyles.button(button, hierarchy, ButtonSize.MD, fullWidth = true)
        button.setOnClickListener { if (!busy) onTap() }
        return button
    }

    /** Account-style sheet control. The primary scan action is a capsule; the others are plain. */
    private fun sheetButton(label: String, primary: Boolean, onTap: () -> Unit): Button {
        val button = Button(this)
        button.text = label
        button.contentDescription = label
        GalaxyChrome.action(
            button, if (primary) GalaxyChrome.Tone.FILLED else GalaxyChrome.Tone.TEXT,
            palette = DesignTokens.Palette.dark,
        )
        button.setOnClickListener { if (!busy) onTap() }
        return button
    }


    /** A listed Mac's saved record: by its recognition tag (any Bonjour name), else none. */
    private fun matchPaired(m: FoundMac, paired: List<PairedMac>): PairedMac? {
        val tag = m.tag ?: return null
        return paired.firstOrNull { p -> p.recognitionKey?.let { RecognitionTag.matches(tag, it) } == true }
    }

    private fun actionButton(label: String, primary: Boolean, onTap: () -> Unit): Button {
        val button = Button(this)
        button.text = label
        DiscoveryStyle.styleAction(button, primary = primary, compact = true)
        button.setOnClickListener { if (!busy) onTap() }
        return button
    }

    /** Cover, a book page, and large text stack the account action under its label. */
    private fun stackActions(widthPx: Int = columnWidthPx): Boolean {
        val density = resources.displayMetrics.density
        val widthDp = if (widthPx > 0 && density > 0f) widthPx / density
            else resources.configuration.screenWidthDp.toFloat()
        return widthDp < 480f || resources.configuration.fontScale >= 1.3f
    }

    private fun scopeMacName(): String? {
        val id = selectedOnlineNode() ?: return null
        store.pairedMacs().firstOrNull { it.nodeID == id }?.name?.takeIf { it.isNotBlank() }?.let { return it }
        return netSnap.peers.firstOrNull { it.id == id }?.name?.ifBlank { "Mac" } ?: "Mac"
    }

    private fun setStatus(text: String?) {
        statusText = text?.takeIf { it.isNotEmpty() }
        if (::connectRoot.isInitialized) renderList()
    }

    private fun tapFound(m: FoundMac) {
        cancelReconnect()
        waitingFor = null
        val mac = matchPaired(m, store.pairedMacs())
        when {
            m.door == Door.PLAIN -> startSession(Connection(Target(m.host, m.port, null, plain = true), m.serviceName, null))
            mac != null -> tapPaired(mac, m)
            m.door == Door.OPEN -> startSession(Connection(Target(m.host, m.port, null), m.serviceName, null))
            else -> pair(m.host, m.port, m.serviceName)
        }
    }

    /** Asks the Mac to show its code, then takes the code typed here. */
    private fun pair(host: String, port: Int, name: String) {
        busy = true
        setStatus("Asking $name for a code…")
        work.execute {
            try {
                val asked = Pairing.ask(host, port, store.identity, store.deviceName, store.model)
                main.post {
                    busy = false
                    when (asked.result.reason) {
                        PairResult.SHOWN -> { setStatus(null); askCode(host, port, name, asked.macFingerprint, null) }
                        PairResult.CLOSED -> {
                            // The remote door never opens a window by itself: the person opens it on the Mac.
                            setStatus(null)
                            askCode(host, port, name, asked.macFingerprint,
                                "On the Mac, choose Pair Device… in the AppShare menu, then type the code it shows.")
                        }
                        else -> setStatus(Pairing.describe(asked.result, name))
                    }
                }
            } catch (e: javax.net.ssl.SSLException) {
                // The remote door takes pairing connections only while the Mac shows its window.
                Log.w(TAG, "ask: $e")
                main.post {
                    busy = false
                    setStatus(null)
                    askCode(host, port, name, null,
                        "On the Mac, choose Pair Device… in the AppShare menu, then type the code it shows.")
                }
            } catch (e: Exception) {
                Log.w(TAG, "ask: $e")
                main.post { busy = false; setStatus(networkWords(e, name)) }
            }
        }
    }

    private fun askCode(host: String, port: Int, name: String, macFp: ByteArray?, note: String?) {
        // Back or a tap outside withdraws the ask too, so the Mac's window closes.
        showCodeDialog("Enter the code from $name", note, onCancel = { cancelAsk(host, port, macFp) }) { code ->
            pairWithCode(host, port, name, macFp, code)
        }
    }

    /** Pair and Cancel share the field's width, so their centers line up. 48dp tall, like the field. */
    private fun showCodeDialog(title: String, note: String?, onCancel: (() -> Unit)?, onCode: (String) -> Unit) {
        val field = EditText(this)
        val (entry, rows) = pairCodeEntry(field)
        val box = LinearLayout(this)
        box.orientation = LinearLayout.VERTICAL
        val pad = dp(DesignTokens.Layout.WINDOW_PADDING_DP)
        box.setPadding(pad, dp(DesignTokens.Space.SM_DP), pad, dp(DesignTokens.Space.SM_DP))
        box.addView(sheetMark(ViewerGlyph.KEYBOARD), lp(bottom = DesignTokens.Space.SM_DP))
        if (note != null) {
            val noteView = TextView(this)
            noteView.text = note
            DiscoveryStyle.styleMuted(noteView)
            box.addView(noteView, lp(bottom = DesignTokens.Space.SM_DP))
        }
        box.addView(inputLabel("Pairing code"), lp(bottom = DesignTokens.Space.XS_DP))
        box.addView(entry, lp())
        val pair = actionButton(DiscoveryStyle.Copy.PAIR, primary = true) {}
        GalaxyStyles.button(pair, ButtonHierarchy.PRIMARY, ButtonSize.LG, fullWidth = true)
        val cancel = groupButton("Cancel", ButtonHierarchy.SECONDARY) {}
        box.addView(buttonGroup(cancel, pair), lp(top = DesignTokens.Space.MD_DP))
        val dialog = AlertDialog.Builder(this).setTitle(title)
            .setView(ScrollView(this).apply { addView(box) }).create()
        if (onCancel != null) dialog.setOnCancelListener { onCancel() }
        pair.setOnClickListener {
            val (code, _) = PairingCode.check(field.text.toString())
            if (code == null) {
                rows.render(phase = CodePhase.Error("The code has 6 digits."))
                rows.shake()
                return@setOnClickListener
            }
            dialog.setOnCancelListener(null)
            dialog.dismiss()
            onCode(code)
        }
        cancel.setOnClickListener { if (onCancel != null) dialog.cancel() else dialog.dismiss() }
        field.setOnEditorActionListener { _, _, _ -> pair.performClick(); true }
        dialog.setOnShowListener {
            field.requestFocus()
            dialog.window?.let { dialogWindow ->
                val previous = dialogWindow.attributes.softInputMode
                dialogWindow.setSoftInputMode(
                    (previous and WindowManager.LayoutParams.SOFT_INPUT_MASK_STATE.inv()) or
                        WindowManager.LayoutParams.SOFT_INPUT_STATE_VISIBLE,
                )
            }
        }
        GalaxyChrome.show(dialog, sheet = true, anchor = window.decorView, workspace = ::dialogWorkspace, keyboardInput = true)
    }

    /**
     * The typed six-digit code: one row of six C4 cells (3 + 3) drawn over [field], which stays the real,
     * invisible input so typing, paste, autofill and a hardware keyboard stay native.
     */
    private fun pairCodeEntry(field: EditText): Pair<View, PairCodeRow> {
        val rows = PairCodeRow(this)
        field.inputType = InputType.TYPE_CLASS_NUMBER
        field.imeOptions = android.view.inputmethod.EditorInfo.IME_FLAG_NO_EXTRACT_UI or android.view.inputmethod.EditorInfo.IME_ACTION_DONE
        field.filters = arrayOf(PairCodeRow.digitsFilter())
        field.setAutofillHints("smsOTPCode")     // androidx HintConstants.AUTOFILL_HINT_SMS_OTP
        field.hint = "6-digit code"
        field.background = null
        field.isCursorVisible = false
        field.alpha = 0f
        field.addTextChangedListener(object : android.text.TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {}
            override fun afterTextChanged(s: android.text.Editable?) { rows.render(s?.toString().orEmpty(), CodePhase.Entry) }
        })
        field.setOnFocusChangeListener { _, hasFocus -> rows.render(focused = hasFocus) }
        rows.render(focused = field.hasFocus())
        val frame = FrameLayout(this)
        frame.addView(rows, FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT,
            Gravity.CENTER_HORIZONTAL))
        frame.addView(field, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        return frame to rows
    }

    private fun cancelAsk(host: String, port: Int, macFp: ByteArray?) {
        if (macFp == null) return     // no ask was made (the Mac's own window)
        work.execute { Pairing.cancel(host, port, store.identity, store.deviceName, store.model, macFp) }
    }

    private fun pairWithCode(host: String, port: Int, name: String, macFp: ByteArray?, code: String) {
        busy = true
        setStatus("Pairing with $name…")
        work.execute {
            try {
                val (mac, result) = comparing(name) { Pairing.pairWithCode(host, port, store.identity, store.deviceName, store.model, code, macFp, it) }
                main.post {
                    busy = false
                    if (mac != null) {
                        mac.lastHost = host; mac.lastPort = port
                        store.save(mac, newPairing = true)
                        setStatus(null)
                        startSession(Connection(Target(host, port, mac.fingerprint), mac.name, mac))
                    } else if ((result.reason == PairResult.CODE && (result.triesLeft ?: 0) > 0) || result.reason == PairResult.BUSY) {
                        askCode(host, port, name, macFp, Pairing.describe(result, name))
                    } else {
                        setStatus(Pairing.describe(result, name))
                    }
                }
            } catch (e: Exception) {
                Log.w(TAG, "pair: $e")
                main.post { busy = false; setStatus(networkWords(e, name)) }
            }
        }
    }

    /** An external `appshare://pair` link. `appshare://network-pair` is scanned in the app and is not accepted here. */
    private fun handleLink(intent: Intent?) {
        val data = intent?.data?.toString() ?: return
        intent.data = null
        if (data.trim().lowercase().startsWith("appshare://network-pair")) {
            setStatus("Scan the Mac's code with Scan Mac QR.")
            return
        }
        val link = PairLink.parse(data) ?: run { setStatus("That pairing link isn't valid."); return }
        AlertDialog.Builder(this)
            .setTitle("Pair with ${link.name}?")
            .setMessage("Only pair with a Mac you own, from a code it is showing now.")
            .setPositiveButton("Pair") { _, _ -> pairWithLink(link) }
            .setNegativeButton("Cancel", null)
            .showSheet()
    }

    private fun pairWithLink(link: PairLink) {
        busy = true
        setStatus("Pairing with ${link.name}…")
        work.execute {
            // The link's own addresses at its port, then any Mac listed here (its home door): the
            // pin makes a wrong one fail at once.
            val tries = (link.addresses + found.filter { it.door != Door.PLAIN }.map { it.host to it.port })
                .filter { (host, _) -> NetAddress.allowsDirect(host) }
            var last: Exception? = null
            for ((host, port) in tries) {
                try {
                    val (mac, result) = comparing(link.name) { Pairing.pairWithLink(host, port, store.identity, store.deviceName, store.model, link, it) }
                    main.post {
                        busy = false
                        if (mac != null) {
                            mac.lastHost = host; mac.lastPort = port
                            store.save(mac, newPairing = true)
                            setStatus(null)
                            startSession(Connection(Target(host, port, mac.fingerprint), mac.name, mac))
                        } else setStatus(Pairing.describe(result, link.name))
                    }
                    return@execute
                } catch (e: Pairing.Declined) {
                    main.post { busy = false; setStatus(networkWords(e, link.name)) }
                    return@execute
                } catch (e: Exception) { last = e }
            }
            main.post { busy = false; setStatus(last?.let { networkWords(it, link.name) } ?: "Couldn't reach ${link.name}.") }
        }
    }

    private fun onAccount(snap: AccountSnapshot) {
        val previous = netSnap
        loginCancelled = snap.failure == "login-unfinished"
        val tried = autoTried
        if (snap.state == "running" && tried != null && snap.peers.none { it.online && it.id == tried.substringAfter(':') }) autoTried = null
        netSnap = snap
        if (connectPending && (routeLookup != null || current?.nodeId != null) && !sameNetwork(previous, snap)) {
            val retryLookup = routeLookup?.retry == true
            invalidateConnection()
            setStatus(snap.banner(loginCancelled))
            if (retryLookup) scheduleReconnect()
        }
        renderList()
        tryRedeem()
        if (inForeground && !stopped) {
            // A dial still in flight keeps the pending network mac until it fails or this deadline.
            refreshPendingSignIn()
            if (session == null && !busy) consumePendingNetwork()
            resumeEmbeddedIfReady()
            considerAuto()
        }
    }

    private fun openLogin(url: String) {
        if (!OfficialLogin.allows(url) || !inForeground) return
        cover = Cover.AUTH
        loginCancelled = false
        try {
            startActivity(Intent(Intent.ACTION_VIEW, android.net.Uri.parse(url)))
        } catch (_: Exception) {
            cover = Cover.NONE
            hub.browserReturned()
            setStatus("Couldn't open the sign-in page.")
        }
    }

    private fun requestNetworkLogin() {
        loginCancelled = false
        startNetworkIfNeeded(immediate = true)
        hub.requestLogin()
    }

    private fun confirmSignOut() {
        AlertDialog.Builder(this)
            .setTitle("Sign out of AppShare Network?")
            .setMessage("This phone's saved sign-in is removed. Paired Macs stay on this phone.")
            .setPositiveButton("Sign out") { _, _ ->
                endSession(byUser = true)
                autoTried = null
                clearOffer()
                hub.logout()
            }
            .setNegativeButton("Cancel", null)
            .showSheet()
            .destructiveConfirm()
    }

    /** Forget Mac and Sign Out confirm with destructiveSecondary, so the error hue rides on the word. */
    private fun AlertDialog.destructiveConfirm(): AlertDialog = apply {
        getButton(AlertDialog.BUTTON_POSITIVE)?.let { GalaxyStyles.button(it, ButtonHierarchy.DESTRUCTIVE_SECONDARY) }
        getButton(AlertDialog.BUTTON_NEGATIVE)?.let { GalaxyStyles.button(it, ButtonHierarchy.TERTIARY) }
    }

    private fun selectedOnlineNode(): String? {
        val online = netSnap.peers.filter { it.online }
        pairTarget?.let { id -> if (online.any { it.id == id }) return id }
        val selected = store.selectedMacID?.let { macId ->
            store.pairedMacs().firstOrNull { it.macID == macId }?.nodeID
        }
        if (selected != null && online.any { it.id == selected }) return selected
        return online.singleOrNull()?.id
    }

    /**
     * Dials only the link's LAN candidates. The secret is wiped when the attempt ends, and if the
     * handoff sits longer than the scanner's own hold.
     */
    private fun pairLanLink(link: PairLink) {
        val takenAt = SystemClock.elapsedRealtime()
        if (busy || stopped) {
            link.secret.fill(0)
            return
        }
        busy = true
        val name = link.name
        setStatus("Pairing with $name…")
        try {
            work.execute {
                try {
                    if (SystemClock.elapsedRealtime() - takenAt > LAN_HOLD_MS) {
                        main.post { busy = false; setStatus(DiscoveryStyle.Copy.CODE_EXPIRED) }
                        return@execute
                    }
                    val targets = resolveLanPairAddresses(link.addresses)
                    if (targets.isEmpty()) {
                        main.post { busy = false; setStatus(DiscoveryStyle.Copy.LOCAL_ONLY) }
                        return@execute
                    }
                    var last: Exception? = null
                    for ((host, port) in targets) {
                        try {
                            val (mac, result) = comparing(name) {
                                Pairing.pairWithLink(host, port, store.identity, store.deviceName, store.model, link, it)
                            }
                            main.post {
                                busy = false
                                if (mac != null) {
                                    mac.lastHost = host
                                    mac.lastPort = port
                                    store.save(mac, newPairing = true)
                                    setStatus(null)
                                    startSession(Connection(Target(host, port, mac.fingerprint), mac.name, mac))
                                } else setStatus(Pairing.describe(result, name))
                            }
                            return@execute
                        } catch (e: Pairing.Declined) {
                            main.post { busy = false; setStatus(networkWords(e, name)) }
                            return@execute
                        } catch (e: Exception) {
                            last = e
                        }
                    }
                    main.post {
                        busy = false
                        setStatus(last?.let { networkWords(it, name) } ?: DiscoveryStyle.Copy.LOCAL_ONLY)
                    }
                } finally {
                    link.secret.fill(0)
                }
            }
        } catch (e: Exception) {
            link.secret.fill(0)
            busy = false
            setStatus(networkWords(e, name))
        }
    }

    /** Typed Add a Mac path: one LAN address and the 6-digit code. No discovered or public host. */
    private fun pairTypedLan(endpoint: Pair<String, Int>, code: String) {
        if (busy || stopped) return
        busy = true
        val (host, port) = endpoint
        setStatus("Pairing…")
        work.execute {
            val targets = resolveLanPairAddresses(listOf(host to port))
            if (targets.isEmpty()) {
                main.post { busy = false; setStatus(DiscoveryStyle.Copy.LOCAL_ONLY) }
                return@execute
            }
            var last: Exception? = null
            for ((dialHost, dialPort) in targets) {
                try {
                    val (mac, result) = comparing("your Mac") {
                        Pairing.pairWithCode(dialHost, dialPort, store.identity, store.deviceName, store.model, code, null, it)
                    }
                    main.post {
                        busy = false
                        if (mac != null) {
                            mac.lastHost = dialHost
                            mac.lastPort = dialPort
                            store.save(mac, newPairing = true)
                            setStatus(null)
                            startSession(Connection(Target(dialHost, dialPort, mac.fingerprint), mac.name, mac))
                        } else setStatus(Pairing.describe(result, host))
                    }
                    return@execute
                } catch (e: Pairing.Declined) {
                    main.post { busy = false; setStatus(networkWords(e, host)) }
                    return@execute
                } catch (e: Exception) {
                    last = e
                }
            }
            main.post {
                busy = false
                setStatus(last?.let { networkWords(it, host) } ?: DiscoveryStyle.Copy.LOCAL_ONLY)
            }
        }
    }

    /** `host`, `host:port`, or `[ipv6]:port`. The port defaults to the Mac's remote port, 7455. */
    private fun typedLanEndpoint(raw: String): Pair<String, Int>? {
        val text = raw.trim()
        if (text.isEmpty() || "://" in text || '/' in text || '#' in text || text.any { it.isWhitespace() }) return null
        val host: String
        val port: Int
        if (text.startsWith("[")) {
            val end = text.indexOf(']')
            if (end <= 1) return null
            host = text.substring(1, end)
            port = if (end + 1 == text.length) 7455 else {
                if (text.getOrNull(end + 1) != ':') return null
                text.substring(end + 2).toIntOrNull() ?: return null
            }
        } else if (text.count { it == ':' } == 1) {
            val colon = text.indexOf(':')
            host = text.substring(0, colon)
            port = text.substring(colon + 1).toIntOrNull() ?: return null
        } else {
            host = text
            port = 7455
        }
        if (host.isEmpty() || port !in 1..65535) return null
        return host to port
    }

    private fun scanMacQr() {
        if (!inForeground) return
        val id = selectedOnlineNode() ?: run {
            setStatus("Choose a Mac on AppShare Network, or wait until it is online.")
            return
        }
        pairTarget = id
        startActivityForResult(NetworkPairScanner.intent(this, id), REQUEST_NETWORK_PAIR)
    }

    private fun enterCode() {
        val id = selectedOnlineNode() ?: run {
            setStatus("No Mac is online on AppShare Network.")
            return
        }
        val peer = netSnap.peers.firstOrNull { it.id == id && it.online } ?: return
        pairTarget = id
        pairEmbedded(peer)
    }

    private fun offerFirstPair(peer: NetPeer) {
        val label = peer.name.ifBlank { "Mac" }
        AlertDialog.Builder(this)
            .setTitle(label)
            .setMessage("Scan the code on this Mac, or type the 6 digits it shows.")
            .setPositiveButton("Scan") { _, _ -> pairTarget = peer.id; scanMacQr() }
            .setNegativeButton("Enter a code") { _, _ -> pairTarget = peer.id; pairEmbedded(peer) }
            .showSheet()
    }

    private fun holdOffer(qr: NetworkPairQr, node: String) {
        clearOffer()
        armedQr = qr
        armedNode = node
        pairTarget = node
        offerPrompted = false
        offerExpiry = System.currentTimeMillis() + OFFER_MS
        main.postDelayed(expireOffer, OFFER_MS)
    }

    private fun clearOffer() {
        main.removeCallbacks(expireOffer)
        val dialog = offerDialog
        offerDialog = null
        dialog?.setOnCancelListener(null)
        dialog?.dismiss()
        val qr = armedQr
        armedQr = null
        armedNode = null
        offerPrompted = false
        offerExpiry = 0L
        qr?.close()
    }

    private fun tryRedeem() {
        val qr = armedQr ?: return
        val node = armedNode ?: return
        if (!inForeground || stopped || busy || session != null) return
        if (System.currentTimeMillis() >= offerExpiry) {
            clearOffer()
            return
        }
        if (qr.nodeID != node || pairTarget != node) {
            clearOffer()
            setStatus("That code is for a different Mac.")
            return
        }
        if (netSnap.state != "running" || netSnap.peers.none { it.id == node && it.online }) return
        if (offerPrompted) return
        offerPrompted = true
        val dialog = AlertDialog.Builder(this)
            .setTitle("Pair with this Mac?")
            .setMessage("Only pair with a Mac you own, from a code it is showing now.")
            .setPositiveButton("Pair") { _, _ -> redeemOffer(qr, node) }
            .setNegativeButton("Cancel") { _, _ -> clearOffer() }
            .setOnCancelListener { clearOffer() }
            .create()
        offerDialog = dialog
        GalaxyChrome.show(dialog, sheet = true, anchor = window.decorView, workspace = ::dialogWorkspace)
    }

    private fun redeemOffer(qr: NetworkPairQr, node: String) {
        if (armedQr !== qr) return
        armedQr = null
        armedNode = null
        offerDialog = null
        main.removeCallbacks(expireOffer)
        if (!inForeground || stopped || netSnap.state != "running" || netSnap.peers.none { it.id == node && it.online }) {
            qr.close()
            setStatus("That Mac isn't online on AppShare Network.")
            return
        }
        busy = true
        setStatus("Pairing…")
        work.execute {
            try {
                val (mac, result) = comparing("the Mac") { qr.pair(node, hub.controller, store.identity, store.deviceName, store.model, it) }
                main.post {
                    busy = false
                    if (mac == null) {
                        if (inForeground) setStatus(Pairing.describe(result, "The Mac"))
                        return@post
                    }
                    mac.nodeID = node
                    mac.lastHost = null
                    mac.lastPort = null
                    store.save(mac, verifiedNode = true, newPairing = true)
                    store.selectedMacID = mac.macID
                    autoHold = false
                    if (!inForeground || stopped) return@post
                    startEmbedded(mac, node, explicit = true)
                }
            } catch (e: Exception) {
                qr.close()
                main.post {
                    busy = false
                    if (inForeground) setStatus(if (e is Pairing.Declined) networkWords(e, "the Mac") else "No path to that Mac.")
                }
            }
        }
    }

    private fun pairEmbedded(peer: NetPeer) {
        if (!inForeground || stopped || !peer.online || netSnap.state != "running") return
        val knownPin = store.pairedMacs().firstOrNull { it.nodeID == peer.id }?.fingerprint
        askCodeEmbedded(peer, knownPin,
            "Choose Pair Device on the Mac, then enter the code shown there.")
    }

    private fun askCodeEmbedded(peer: NetPeer, macFp: ByteArray?, note: String?) {
        val label = peer.name.ifBlank { "Mac" }
        showCodeDialog("Enter the code from $label", note, onCancel = null) { code ->
            pairEmbeddedCode(peer, macFp, code)
        }
    }

    private fun pairEmbeddedCode(peer: NetPeer, macFp: ByteArray?, code: String) {
        val label = peer.name.ifBlank { "Mac" }
        busy = true
        setStatus("Pairing with $label…")
        work.execute {
            val bridge = hub.dial(peer.id)
            if (bridge == null) {
                main.post { busy = false; if (inForeground) setStatus("No path to $label.") }
                return@execute
            }
            try {
                val (mac, result) = comparing(label) { Pairing.pairWithCode(bridge, store.identity, store.deviceName, store.model, code, macFp, it) }
                main.post {
                    busy = false
                    if (mac == null) {
                        if (!inForeground) return@post
                        if ((result.reason == PairResult.CODE && (result.triesLeft ?: 0) > 0) || result.reason == PairResult.BUSY) {
                            askCodeEmbedded(peer, macFp, Pairing.describe(result, label))
                        } else setStatus(Pairing.describe(result, label))
                        return@post
                    }
                    mac.nodeID = peer.id
                    mac.lastHost = null
                    mac.lastPort = null
                    store.save(mac, verifiedNode = true, newPairing = true)
                    store.selectedMacID = mac.macID
                    autoHold = false
                    if (inForeground && !stopped) startEmbedded(mac, peer.id, explicit = true)
                }
            } catch (e: Exception) {
                main.post { busy = false; if (inForeground) setStatus(if (e is Pairing.Declined) networkWords(e, label) else "No path to $label.") }
            } finally {
                hub.release(bridge.handle)
            }
        }
    }

    private fun managePaired() {
        val paired = store.pairedMacs()
        if (paired.isEmpty()) { setStatus("No Macs paired yet."); return }
        val names = paired.map { "${it.name}  (${it.macID.take(6)})" }.toTypedArray()
        AlertDialog.Builder(this)
            .setTitle("Forget a Mac")
            .setItems(names) { _, i -> confirmForget(paired[i]) }
            .setNegativeButton("Done", null)
            .showSheet()
    }

    private fun confirmForget(mac: PairedMac) {
        AlertDialog.Builder(this)
            .setTitle("Forget ${mac.name}?")
            .setMessage("This phone will need its code again to connect. Remove the phone on the Mac too: AppShare › Settings › Devices.")
            .setPositiveButton("Forget") { _, _ ->
                val id = mac.macID
                if (current?.mac?.macID == id || routeLookup?.macIDs?.contains(id) == true) {
                    endSession(byUser = true, quiet = true)
                }
                if (waitingFor?.mac?.macID == id) waitingFor = null
                if (store.selectedMacID == id) store.selectedMacID = null
                autoHold = true
                autoTried = null
                if (armedNode != null && store.pairedMacs().any { it.macID == id && it.nodeID == armedNode }) clearOffer()
                store.forget(id)
                renderList()
            }
            .setNegativeButton("Cancel", null)
            .showSheet()
            .destructiveConfirm()
    }

    /**
     * Runs one pairing [attempt] (on a work thread) that asks the Mac for the comparison. Once its
     * kind 19 is out, the six digits sheet shows for [mac]; it leaves with the attempt, on the main
     * thread, before the attempt's own result reaches it. A Don't Match tapped first ends in Declined.
     */
    private fun <T> comparing(mac: String, attempt: ((PairComparison) -> Unit) -> T): T =
        Pairing.withComparison(attempt, show = { line -> main.post { showComparison(line, mac) } },
            end = ::endComparison, onMain = ::onMainAndWait)

    /** Runs [block] on the main thread and waits for it, so it orders with the sheet's taps. */
    private fun onMainAndWait(block: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) return block()
        val done = java.util.concurrent.CountDownLatch(1)
        main.post { try { block() } finally { done.countDown() } }
        done.await()
    }

    /** "Does <Mac> show this code?": the six digits as tiles, Codes Match and Don't Match. */
    private fun showComparison(line: PairComparison, mac: String) {
        compareSheet?.let { (old, _) -> endComparison(old) }
        if (line.declined) return
        val box = LinearLayout(this)
        box.orientation = LinearLayout.VERTICAL
        val pad = dp(DesignTokens.Layout.WINDOW_PADDING_DP)
        box.setPadding(pad, dp(DesignTokens.Space.SM_DP), pad, dp(DesignTokens.Space.SM_DP))
        box.addView(compareTiles(line.code), lp(bottom = DesignTokens.Space.MD_DP))
        val caption = TextView(this)
        caption.text = "Pair only if both screens show the same six digits. Accept here and on your Mac."
        DiscoveryStyle.styleMuted(caption)
        // TalkBack reads the caption again when Codes Match changes it.
        caption.accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
        box.addView(caption)
        val match = Button(this)
        match.text = "Codes Match"
        DiscoveryStyle.styleAction(match, primary = true, compact = true)
        val differ = Button(this)
        differ.text = "Don\u2019t Match"
        DiscoveryStyle.styleAction(differ, primary = false, compact = true)
        box.addView(match, lp(top = DesignTokens.Space.MD_DP))
        box.addView(differ, lp(top = DesignTokens.Space.SM_DP))
        val dialog = AlertDialog.Builder(this).setTitle("Does $mac show this code?")
            .setView(ScrollView(this).apply { addView(box) }).create()
        dialog.setCanceledOnTouchOutside(false)
        // Back is Don't Match: the pairing connection closes and the Mac saves nothing.
        dialog.setOnCancelListener { declineComparison(line) }
        match.setOnClickListener {
            if (line.accepted || line.declined) return@setOnClickListener
            work.execute { line.accept() }
            caption.text = "Now choose Trust on your Mac if it shows the same six digits."
            match.isEnabled = false
            match.text = "Waiting for your Mac\u2026"
        }
        differ.setOnClickListener { declineComparison(line) }
        compareSheet = line to dialog
        GalaxyChrome.show(dialog, sheet = true, anchor = window.decorView, workspace = ::dialogWorkspace)
    }

    /** Two rows of digit tiles, the same groups the Mac shows. TalkBack reads one digit at a time. */
    private fun compareTiles(code: String): View {
        val row = LinearLayout(this)
        row.orientation = LinearLayout.HORIZONTAL
        row.gravity = Gravity.CENTER
        row.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_YES
        row.contentDescription = "Code " + code.toList().joinToString(" ")
        val density = resources.displayMetrics.density
        PairingCompareCode.tileGroups(code).forEachIndexed { g, group ->
            group.forEachIndexed { i, digit ->
                val tile = TextView(this)
                tile.text = digit.toString()
                tile.gravity = Gravity.CENTER
                tile.setTextColor(DesignTokens.Neutral.TEXT)
                GalaxyType.MONO.style(tile)
                tile.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
                tile.background = android.graphics.drawable.GradientDrawable().apply {
                    setColor(DesignTokens.Neutral.CONTROL)
                    cornerRadius = DesignTokens.Layout.CONTROL_RADIUS_DP * density
                    setStroke((DesignTokens.Layout.HAIRLINE_DP * density).toInt().coerceAtLeast(1), DesignTokens.Neutral.DIVIDER)
                }
                val gap = when {
                    i > 0 -> dp(DesignTokens.Space.XS_DP)
                    g > 0 -> dp(DesignTokens.Space.MD_DP)
                    else -> 0
                }
                row.addView(tile, LinearLayout.LayoutParams(dp(38), dp(50)).apply { marginStart = gap })
            }
        }
        return row
    }

    /** Don't Match (or Back): closes the pairing connection off the main thread; the attempt ends declined. */
    private fun declineComparison(line: PairComparison) {
        // Recorded here, on the tap, so a grant already on its way cannot be kept.
        line.refuse()
        work.execute { line.decline() }
        endComparison(line)
    }

    private fun endComparison(line: PairComparison) {
        val (shown, dialog) = compareSheet ?: return
        if (shown !== line) return
        compareSheet = null
        dialog.setOnCancelListener(null)
        if (dialog.isShowing) dialog.dismiss()
    }

    private fun networkWords(e: Exception, name: String): String = when (e) {
        is Pairing.Declined -> "Not paired: the codes didn't match. If you pair with $name again and they still differ, " +
            "something between this phone and the Mac may be listening."
        is Tls.PinRefused -> "$name has a new key since this phone paired. Forget it (Paired Macs…), then tap it to pair again."
        is Tls.AlpnRefused -> "AppShare on $name is incompatible with this version."
        is java.net.SocketTimeoutException -> "$name didn't answer."
        is java.net.ConnectException -> "$name refused the connection. Is AppShare open on it?"
        is java.net.UnknownHostException -> "Couldn't find $name."
        is javax.net.ssl.SSLHandshakeException -> "$name refused this phone. On the Mac, check AppShare › Settings › Devices; you may need to pair again."
        else -> "Couldn't reach $name: ${e.message ?: e.javaClass.simpleName}"
    }

    // ---------------------------------------------------------------- The session

    private fun tapPaired(mac: PairedMac, nearby: FoundMac? = null) {
        if (!inForeground || stopped || busy || session != null) return
        val saved = savedMac(mac) ?: return
        clearOffer()
        if (DiscoveryRetry.pairedTapSupersedesPending()) clearPendingNetwork()
        cancelReconnect()
        reconnectAttempt = 0
        waitingFor = null
        store.selectedMacID = saved.macID
        val host = nearby?.host ?: saved.lastHost
        val port = nearby?.port ?: saved.lastPort ?: 7455
        val connectivity = getSystemService(ConnectivityManager::class.java)
        val cellular = connectivity?.getNetworkCapabilities(connectivity.activeNetwork)
            ?.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) == true
        if (host == null || (nearby == null && cellular)) {
            routeSaved(saved, reportUnavailable = true)
        } else {
            startSession(Connection(Target(host, port, saved.fingerprint), saved.name, saved), networkFallback = true)
        }
    }

    private fun savedMac(mac: PairedMac) = store.pairedMacs().firstOrNull {
        it.macID == mac.macID && it.fingerprint.contentEquals(mac.fingerprint)
    }

    private fun routeSaved(mac: PairedMac, reportUnavailable: Boolean, retry: Boolean = false): Boolean {
        if (netSnap.state == "stopped") {
            startNetworkIfNeeded(immediate = true)
            val node = mac.nodeID?.takeIf { EmbeddedIds.isStable(it) }
            if (node != null) {
                startEmbedded(mac, node, explicit = !retry)
            } else {
                armPendingNetwork(mac, retry)
            }
            return true
        }
        val plan = AppShareRoute.pairedNetwork(mac.nodeID, netSnap)
        when (plan.plan) {
            Plan.EMBEDDED -> plan.nodeId?.let { startEmbedded(mac, it, explicit = !retry) }
            Plan.PIN -> {
                val candidates = netSnap.peers.filter { it.online && EmbeddedIds.isStable(it.id) }.map { it.id to mac }
                lookForSavedPin(candidates, "Looking for ${mac.name}…", retry = retry) { unavailable ->
                    setStatus(if (unavailable) "Couldn't reach ${mac.name}. Try again."
                        else "Couldn't find ${mac.name} on AppShare Network.")
                    if (retry && DiscoveryRetry.retryLanAfterNetworkFailure(reconnectAttempt, wantsLanFallbackRetry(mac))) {
                        scheduleReconnect()
                    }
                }
            }
            Plan.SIGN_IN, Plan.REVOKED -> {
                if (!reportUnavailable) return false
                applySavedRouteRetry(plan.plan, retry) { setStatus(netSnap.banner(loginCancelled)) }
            }
            Plan.DIRECT, Plan.NO_PATH -> {
                if (!reportUnavailable) return false
                applySavedRouteRetry(plan.plan, retry) { setStatus("No path to ${mac.name}.") }
            }
        }
        return true
    }

    /** Sign-in holds the retry. A transient miss re-arms the backoff already used by [scheduleReconnect]. */
    private fun applySavedRouteRetry(plan: Plan, retry: Boolean, heldStatus: () -> Unit) {
        when (DiscoveryRetry.savedRouteRetry(plan, retry)) {
            DiscoveryRetry.SavedRouteRetry.HOLD -> {
                heldStatus()
                cancelReconnect()
                reconnectAttempt = 0
                clearPendingNetwork()
            }
            DiscoveryRetry.SavedRouteRetry.REARM -> {
                scheduleReconnect()
                if (reconnectRunnable == null) heldStatus()
            }
            null -> heldStatus()
        }
    }

    private fun armPendingNetwork(mac: PairedMac, retry: Boolean) {
        cancelPendingNetworkDeadline()
        pendingNetworkMac = PendingNetworkMac(mac, retry, SystemClock.uptimeMillis())
        setStatus("Starting AppShare Network…")
        schedulePendingDeadline()
    }

    private fun schedulePendingDeadline() {
        cancelPendingNetworkDeadline()
        val deadline = Runnable {
            pendingNetworkDeadline = null
            consumePendingNetwork(deadlineReached = true)
            // Sign-in leaves the entry in place and this tick has spent the timer. Restart it
            // here as well as on the next snapshot, so "starting" is not already expired.
            if (pendingNetworkMac != null) refreshPendingSignIn()
        }
        pendingNetworkDeadline = deadline
        main.postDelayed(deadline, DiscoveryRetry.PENDING_NETWORK_DEADLINE_MS)
    }

    private fun restartPendingClock() {
        val pending = pendingNetworkMac ?: return
        pendingNetworkMac = pending.copy(sinceUptime = SystemClock.uptimeMillis())
        schedulePendingDeadline()
    }

    /**
     * A sign-in snapshot restarts the pending dial's clock and shows [AccountSnapshot.banner].
     * login-unfinished drops the dial. The banner is the one the account snapshot already uses.
     */
    private fun refreshPendingSignIn() {
        if (pendingNetworkMac == null) return
        when (DiscoveryRetry.pendingSignIn(netSnap.state, netSnap.failure, loginCancelled)) {
            DiscoveryRetry.PendingSignIn.ABANDON -> {
                clearPendingNetwork()
                if (session == null && !busy) setStatus(netSnap.banner(loginCancelled))
            }
            DiscoveryRetry.PendingSignIn.HOLD -> {
                if (session != null || busy) return
                val pending = pendingNetworkMac ?: return
                val wanted = pending.retry && wantsLanFallbackRetry(pending.mac)
                val decision = DiscoveryRetry.pendingNetworkDial(
                    netSnap.state, pending.retry, wanted, reconnectAttempt, waitedMillis = 0,
                )
                if (decision != DiscoveryRetry.PendingNetworkDial.WAIT) return
                restartPendingClock()
                setStatus(netSnap.banner(loginCancelled))
            }
            DiscoveryRetry.PendingSignIn.NONE -> {
                if (session == null && !busy && pendingNetworkMac != null && netSnap.state == "starting") {
                    setStatus(netSnap.banner(loginCancelled))
                }
            }
        }
    }

    private fun cancelPendingNetworkDeadline() {
        pendingNetworkDeadline?.let { main.removeCallbacks(it) }
        pendingNetworkDeadline = null
    }

    private fun clearPendingNetwork() {
        pendingNetworkMac = null
        cancelPendingNetworkDeadline()
    }

    /**
     * Applies [pendingNetworkMac] to the latest snapshot. A running snapshot that arrived while
     * the LAN dial was busy is handled here once that dial is free. Returns true when this
     * replaces the caller's next step.
     */
    private fun consumePendingNetwork(deadlineReached: Boolean = false): Boolean {
        val pending = pendingNetworkMac ?: return false
        if (session != null || busy) return false
        val wanted = pending.retry && wantsLanFallbackRetry(pending.mac)
        val waited = SystemClock.uptimeMillis() - pending.sinceUptime
        return when (DiscoveryRetry.pendingNetworkDial(
            netSnap.state, pending.retry, wanted, reconnectAttempt, waited,
            deadlineReached = deadlineReached,
        )) {
            DiscoveryRetry.PendingNetworkDial.ROUTE -> {
                clearPendingNetwork()
                val saved = savedMac(pending.mac)
                if (saved != null) routeSaved(saved, reportUnavailable = true, retry = pending.retry)
                saved != null
            }
            DiscoveryRetry.PendingNetworkDial.DROP -> {
                clearPendingNetwork()
                false
            }
            DiscoveryRetry.PendingNetworkDial.EXPIRED -> {
                clearPendingNetwork()
                setStatus(DiscoveryRetry.PENDING_NETWORK_EXPIRED)
                false
            }
            DiscoveryRetry.PendingNetworkDial.LAN_RETRY -> {
                clearPendingNetwork()
                scheduleReconnect()
                true
            }
            DiscoveryRetry.PendingNetworkDial.WAIT -> false
        }
    }

    /**
     * After a LAN dial fails, a pending network mac owns the next step only when it is this
     * dial's Mac and it routes, retries, or is still inside its deadline. A different Mac,
     * or a dial with nothing pending, keeps the caller's fallback.
     */
    private fun pendingNetworkOwnsDialFailure(failedMacID: String?): Boolean {
        val pending = pendingNetworkMac ?: return false
        if (!DiscoveryRetry.pendingOwnsFailedDial(pending.mac.macID, failedMacID)) return false
        val handled = consumePendingNetwork()
        return handled || pendingNetworkMac != null
    }

    private fun wantsLanFallbackRetry(mac: PairedMac): Boolean {
        val paired = current?.mac ?: return false
        return inForeground && !stopped && !userEnded && !autoHold &&
            paired.macID == mac.macID && paired.fingerprint.contentEquals(mac.fingerprint)
    }

    private fun unlinkedPairings(paired: List<PairedMac>) =
        paired.filter {
            AppShareRoute.pairedNetwork(it.nodeID, netSnap).plan == Plan.PIN
        }

    private fun tapUnlinkedPeer(peer: NetPeer) {
        if (!AppShareRoute.embeddedReady(peer.id, netSnap) || !EmbeddedIds.isStable(peer.id)) return
        val candidates = unlinkedPairings(store.pairedMacs()).map { peer.id to it }
        if (candidates.isEmpty()) {
            offerFirstPair(peer)
            return
        }
        lookForSavedPin(candidates, "Checking saved pairing…") { unavailable ->
            if (unavailable || !AppShareRoute.embeddedReady(peer.id, netSnap)) {
                setStatus("Couldn't check the saved pairing. Try again.")
            }
            else {
                setStatus(null)
                offerFirstPair(peer)
            }
        }
    }

    private fun sameNetwork(expected: AccountSnapshot, actual: AccountSnapshot) =
        actual.state == "running" && !actual.remoteRevoked &&
            actual.account == expected.account && actual.tailnet == expected.tailnet

    private fun networkCurrent(expected: AccountSnapshot): Boolean {
        val actual = hub.controller.snapshot
        return hub.controller.alive && sameNetwork(expected, actual)
    }

    private fun lookForSavedPin(candidates: List<Pair<String, PairedMac>>, status: String, retry: Boolean = false, onMiss: (Boolean) -> Unit) {
        if (!inForeground || stopped || busy || session != null) return
        val lookup = RouteLookup(netSnap, candidates.map { it.second.macID }.toSet(), retry)
        if (!networkCurrent(lookup.account)) {
            setStatus(hub.controller.snapshot.banner(loginCancelled))
            if (retry) onMiss(true)
            return
        }
        cancelReconnect()
        reconnectAttempt = DiscoveryRetry.attemptDuringPinLookup(reconnectAttempt, retry)
        waitingFor = null
        val ticket = ++connectionGeneration
        routeLookup = lookup
        connectPending = true
        busy = true
        setStatus(status)
        work.execute {
            var unavailable = false
            var match: Pair<String, PairedMac>? = null
            for ((node, mac) in candidates) {
                if (ticket != connectionGeneration || !networkCurrent(lookup.account)) break
                when (probePin(ticket, node, mac.fingerprint)) {
                    Probe.MATCH -> {
                        match = node to mac
                        break
                    }
                    Probe.MISS -> {}
                    Probe.NONE -> unavailable = true
                }
            }
            main.post {
                if (ticket != connectionGeneration) return@post
                routeLookup = null
                connectPending = false
                busy = false
                if (!inForeground || stopped) return@post
                if (!networkCurrent(lookup.account)) {
                    setStatus(hub.controller.snapshot.banner(loginCancelled))
                    if (retry) onMiss(true)
                    return@post
                }
                val found = match
                if (found == null) {
                    onMiss(unavailable)
                } else {
                    val (node, mac) = found
                    if (!AppShareRoute.embeddedReady(node, hub.controller.snapshot)) {
                        onMiss(true)
                        return@post
                    }
                    val saved = savedMac(mac)
                    if (saved != null) startEmbedded(saved, node, explicit = !retry)
                    else if (retry) onMiss(true)
                }
            }
        }
    }

    private fun considerAuto() {
        if (!inForeground || stopped || busy || session != null || autoHold || streamView != null || armedQr != null) return
        // If a direct Wi-Fi paired Mac is detected, never auto-connect over Tailscale.
        // Otherwise (no direct Wi-Fi Mac detected, cellular/5G, or user manually tapped Connect),
        // connect automatically once Tailscale is running.
        if (hasNearbyPairedMac()) return
        if (netSnap.state != "running" || reconnectAttempt > 0) return
        val online = netSnap.peers.filter { it.online }
        val paired = store.pairedMacs().filter { mac ->
            val id = mac.nodeID
            id != null && EmbeddedIds.isStable(id) && online.any { it.id == id }
        }
        val selected = store.selectedMacID
        val chosen = if (selected != null) paired.firstOrNull { it.macID == selected } ?: return
            else paired.singleOrNull() ?: return
        val node = chosen.nodeID ?: return
        val key = chosen.macID + ":" + node
        if (autoTried == key) return
        autoTried = key
        // Session.connect authenticates the saved pin before sending AppShare traffic.
        startEmbedded(chosen, node, explicit = false)
    }

    private fun probePin(ticket: Long, nodeId: String, pin: ByteArray): Probe {
        val bridge = hub.dial(nodeId) ?: return Probe.NONE
        pendingBridges.add(bridge.handle)
        try {
            if (ticket != connectionGeneration) return Probe.NONE
            val raw = LoopbackDial.open(bridge.port, bridge.proof, Tls.EMBEDDED_HANDSHAKE_MS)
            val connection = Tls.handshake(raw, store.identity, Tls.SESSION_ALPN, pin, Tls.EMBEDDED_HANDSHAKE_MS)
            return connection.socket.use {
                if (connection.macFingerprint?.let { sill.protocol.Crypto.equal(it, pin) } == true) Probe.MATCH else Probe.NONE
            }
        } catch (_: Tls.PinRefused) {
            return Probe.MISS
        } catch (_: Exception) {
            return Probe.NONE
        } finally {
            bridge.wipe()
            pendingBridges.remove(bridge.handle)
            hub.release(bridge.handle)
        }
    }

    private fun startEmbedded(mac: PairedMac, nodeId: String, explicit: Boolean) {
        if (!inForeground || stopped || busy || session != null) return
        if (!explicit && userEnded) return
        if (!explicit && autoHold && windowChoice.handoffPin == null) return
        if (!EmbeddedIds.isStable(nodeId)) { setStatus("No path to ${mac.name}."); return }
        if (explicit) {
            viewerModeResume = null
            autoHold = false
            store.selectedMacID = mac.macID
            autoTried = mac.macID + ":" + nodeId
            reconnectAttempt = 0
            waitingFor = null
            userEnded = false
            abandonHandoffForUserStart()
        }
        cancelReconnect()
        val connection = Connection(Target("embedded", 1, mac.fingerprint), mac.name, mac, nodeId)
        current = connection
        if (!embeddedReady(connection)) {
            if (windowChoice.handoffPin != null) return
            reconnectAttempt = maxOf(1, reconnectAttempt)
            setStatus(if (netSnap.state == "running") "Waiting for ${mac.name}…" else netSnap.banner(loginCancelled))
            return
        }
        val account = netSnap
        val ticket = ++connectionGeneration
        connectPending = true
        busy = true
        setStatus(if (reconnectAttempt > 0) "Reconnecting to ${mac.name}…" else "Connecting to ${mac.name}…")
        work.execute {
            val bridge = hub.dial(nodeId)
            if (bridge == null) {
                main.post { embeddedFailed(ticket, connection, null) }
                return@execute
            }
            pendingBridges.add(bridge.handle)
            if (connectionGeneration != ticket) {
                bridge.wipe()
                pendingBridges.remove(bridge.handle)
                hub.release(bridge.handle)
                return@execute
            }
            try {
                val raw = LoopbackDial.open(bridge.port, bridge.proof, Tls.EMBEDDED_HANDSHAKE_MS)
                lateinit var s: Session
                s = Session(connection.target, store.identity, store.deviceName, BuildInfo.VERSION, BuildInfo.BUILD,
                    listenerFor(ticket) { s }, scopedAudio = audioDecoderName != null, macTerminalSupported = true)
                s.connect(raw)
                main.post {
                    pendingBridges.remove(bridge.handle)
                    if (connectionGeneration != ticket || !inForeground || stopped || current !== connection || userEnded) {
                        s.close()
                        hub.release(bridge.handle)
                        return@post
                    }
                    connectPending = false
                    busy = false
                    val saved = savedMac(mac)
                    if (saved == null || !networkCurrent(account)) {
                        s.close()
                        hub.release(bridge.handle)
                        setStatus(hub.controller.snapshot.banner(loginCancelled))
                        return@post
                    }
                    heldBridge = bridge.handle
                    noteSession(s)
                    mac.nodeID = nodeId
                    store.save(saved.copy(nodeID = nodeId), verifiedNode = true)
                    bindFieldSession(s)
                    attachMic(s)
                    attachAudio(s)
                    showStream()
                    whenLaidOut(streamView!!) { beginStream(s) }
                }
            } catch (e: Exception) {
                pendingBridges.remove(bridge.handle)
                hub.release(bridge.handle)
                main.post { embeddedFailed(ticket, connection, e) }
            }
        }
    }

    private fun embeddedReady(c: Connection) = AppShareRoute.embeddedReady(c.nodeId, netSnap)

    private fun embeddedFailed(ticket: Long, c: Connection, error: Exception?) {
        if (connectionGeneration != ticket || current !== c) return
        connectPending = false
        busy = false
        if (windowChoice.handoffPin != null && !userEnded) {
            if (error is Tls.PinRefused || error is Tls.AlpnRefused || error is javax.net.ssl.SSLHandshakeException) {
                abortSwitch(networkWords(error, c.name))
                holdReconnect()
                return
            }
            if (!inForeground || stopped) return
            continueSwitch()
            return
        }
        if (!inForeground || stopped || userEnded || autoHold) return
        if (error is Tls.PinRefused || error is Tls.AlpnRefused || error is javax.net.ssl.SSLHandshakeException) {
            holdReconnect()
            setStatus(networkWords(error, c.name))
            return
        }
        reconnectAttempt = maxOf(1, reconnectAttempt)
        scheduleReconnect()
    }

    private fun releaseBridge() {
        val handle = heldBridge ?: return
        heldBridge = null
        hub.release(handle)
    }

    private fun startSession(c: Connection, retry: Boolean = false, networkFallback: Boolean = false) {
        val node = c.nodeId
        if (node != null) {
            val mac = c.mac
            if (mac == null) { setStatus("No path to ${c.name}."); return }
            if (DiscoveryRetry.explicitSessionSupersedesPending(retry)) clearPendingNetwork()
            startEmbedded(mac, node, explicit = !retry)
            return
        }
        cancelReconnect()
        if (waitingFor?.mac?.macID != c.mac?.macID || c.mac == null) waitingFor = null
        if (!inForeground || stopped || busy) return
        if (retry && userEnded) return
        if (DiscoveryRetry.explicitSessionSupersedesPending(retry)) {
            viewerModeResume = null
            clearPendingNetwork()
            reconnectAttempt = 0
            if (c.mac != null) autoHold = false
            userEnded = false
            abandonHandoffForUserStart()
        }
        busy = true
        connectPending = true
        val ticket = ++connectionGeneration
        current = c
        setStatus(if (reconnectAttempt > 0) "Reconnecting to ${c.name}…" else "Connecting to ${c.name}…")
        val nearby = c.mac?.let(::nearbyRoute)
        val listed = DiscoveryRetry.isListed(c.target, nearby)
        val timeout = if (networkFallback) AppShareRoute.directDialTimeout(c.mac?.nodeID, netSnap, listed)
            else Tls.DIAL_TIMEOUT_MS
        val canFallBack = networkFallback && (!retry || timeout < Tls.DIAL_TIMEOUT_MS)
        lateinit var s: Session
        s = Session(c.target, store.identity, store.deviceName, BuildInfo.VERSION, BuildInfo.BUILD,
            listenerFor(ticket) { s }, scopedAudio = audioDecoderName != null, macTerminalSupported = true)
        work.execute {
            try {
                if (!c.target.plain && !NetAddress.allowsDirect(c.target.host, NetAddress.lookup(c.target.host))) {
                    main.post {
                        if (ticket != connectionGeneration) return@post
                        connectPending = false
                        busy = false
                        if (windowChoice.handoffPin != null && !userEnded) {
                            continueSwitch()
                            return@post
                        }
                        if (pendingNetworkOwnsDialFailure(c.mac?.macID)) return@post
                        val saved = c.mac?.let(::savedMac)
                        if (!canFallBack || saved == null || !routeSaved(saved, reportUnavailable = true, retry = retry)) {
                            if (retry) scheduleReconnect() else setStatus("No path to ${c.name}.")
                        }
                    }
                    return@execute
                }
                s.connect(directTimeoutMs = timeout)
                main.post {
                    if (ticket != connectionGeneration || current !== c) { s.close(); return@post }
                    connectPending = false
                    busy = false
                    if (stopped || !inForeground || userEnded) { s.close(); return@post }
                    noteSession(s)
                    bindFieldSession(s)
                    attachMic(s)
                    attachAudio(s)
                    c.mac?.let { m ->
                        if (NetAddress.allowsDirect(c.target.host) && (m.lastHost != c.target.host || m.lastPort != c.target.port)) {
                            m.lastHost = c.target.host
                            m.lastPort = c.target.port
                            store.save(m)
                        }
                    }
                    showStream()
                    // The first viewport once the stream screen has its size. It does not ask the host to fit.
                    whenLaidOut(streamView!!) { beginStream(s) }
                }
            } catch (e: Exception) {
                Log.w(TAG, "connect: $e")
                main.post {
                    if (ticket != connectionGeneration || current !== c) return@post
                    connectPending = false
                    busy = false
                    if (windowChoice.handoffPin != null && !userEnded) {
                        if (e is Tls.PinRefused || e is Tls.AlpnRefused || e is javax.net.ssl.SSLHandshakeException) {
                            abortSwitch(networkWords(e, c.name))
                            holdReconnect()
                            return@post
                        }
                        continueSwitch()
                        return@post
                    }
                    if (e is Tls.PinRefused || e is Tls.AlpnRefused || e is javax.net.ssl.SSLHandshakeException) {
                        holdReconnect()
                        setStatus(networkWords(e, c.name))
                        return@post
                    }
                    if (pendingNetworkOwnsDialFailure(c.mac?.macID)) return@post
                    if (networkFallback && e is IOException) {
                        val saved = c.mac?.let(::savedMac)
                        if (saved != null) {
                            val fallBack = if (retry && netSnap.state == "stopped") {
                                inForeground && !stopped && !userEnded && AppShareRoute.startDeferredNetworkAfterLanFailure(
                                    netSnap, hub.isAccountEnabled(), nearbyRoute(saved) != null,
                                )
                            } else canFallBack
                            if (fallBack && routeSaved(saved, reportUnavailable = false, retry = retry)) return@post
                        }
                    }
                    if (reconnectAttempt > 0) scheduleReconnect() else setStatus(networkWords(e, c.name))
                }
            }
        }
    }

    private fun whenLaidOut(v: View, body: () -> Unit) {
        if (v.width > 0 && v.height > 0 && !v.isLayoutRequested) { body(); return }
        v.addOnLayoutChangeListener(object : View.OnLayoutChangeListener {
            override fun onLayoutChange(view: View, l: Int, t: Int, r: Int, b: Int, ol: Int, ot: Int, or: Int, ob: Int) {
                if (view.width == 0 || view.height == 0) return
                view.removeOnLayoutChangeListener(this)
                body()
            }
        })
    }

    /** Binds [session] and drops fit state from the previous one, including a stale window list. */
    private fun noteSession(next: Session?) {
        if (next != null && session === next) return
        if (next != null) clearPendingNetwork()
        stopPickerPreviews(notifyHost = false)
        clearPendingViewerMode()
        clearMirrorControl()
        activeViewerMode = null
        sawViewerModes = false
        startModeTerminal = false
        viewerModeNote = null
        queuedPickerRefresh = null
        if (session !== next) {
            closeMacTerminal()
            signIn?.clear(ScreenSignInLink.Cause.DISCONNECT)
            dismissQuitConfirm()
            disconnectDialog?.dismiss()
        }
        session = next
        streamView?.recallMirrorViewer()
        next?.setViewerModeForeground(inForeground && !stopped)
        if (::galaxyUpdate.isInitialized) galaxyUpdate.onSessionChanged(next)
        if (::fileTransfer.isInitialized) fileTransfer.onSessionChanged(next, revoked = false)
        decoder.bind(next)
        sessionLive = false
        discovery.setSessionActive(false)
        listedSession = null
        fitLaunch = null
        fitSent = false
        fitPicture = null
        virtualDesktopCustomWidth = null
        virtualDesktopCustomHeight = null
        virtualDesktopSent = false
        turnSent = null
        customSent = false
        customWidthSent = null
        customHeightSent = null
        lastViewportWire = null
        sessionMac = if (next != null) current?.mac?.macID else null
        trackpadExplicit = null
        syncMacTerminal()
        if (next != null) streamView?.applyTrackpadMode(false)
    }

    private fun streamFps(): Int {
        @Suppress("DEPRECATION")
        val rate = (if (Build.VERSION.SDK_INT >= 30) display?.refreshRate else windowManager.defaultDisplay.refreshRate) ?: 60f
        return when { rate >= 110 -> 120; rate >= 85 -> 90; else -> 60 }
    }

    /** Quarter turns of this activity's window. The default display can be the other panel on a foldable. */
    private fun virtualDesktopTurn(): Int = when (display?.rotation) {
        android.view.Surface.ROTATION_90 -> 1
        android.view.Surface.ROTATION_180 -> 2
        android.view.Surface.ROTATION_270 -> 3
        else -> 0
    }

    private fun sessionVirtualList(): WindowList? {
        val bound = session ?: return null
        return if (listedSession === bound) windowList else null
    }

    /** One of the bounded sizes, or the panel when both sides are omitted. Only the list for this session counts. */
    private fun setVirtualDesktopCustom(width: Double?, height: Double?) {
        if (sessionVirtualList()?.virtualDesktop != 1) return
        val allowed = (width == 1280.0 && height == 800.0) || (width == 1600.0 && height == 900.0) || (width == 1920.0 && height == 1080.0)
        if (width != null && height != null && allowed) {
            virtualDesktopCustomWidth = width
            virtualDesktopCustomHeight = height
        } else {
            virtualDesktopCustomWidth = null
            virtualDesktopCustomHeight = null
        }
        streamView?.virtualDesktopCustomWidth = virtualDesktopCustomWidth
        streamView?.virtualDesktopCustomHeight = virtualDesktopCustomHeight
        publishViewport()
    }

    /** [fit] is true only after this session's own list advertised `scopedViewport` 1. */
    private fun viewport(picture: ScopedFit.Picture?, fit: Boolean): Map<String, Any?> {
        val virtual = sessionVirtualList()?.virtualDesktop == 1
        val customWidth = virtualDesktopCustomWidth
        val customHeight = virtualDesktopCustomHeight
        val custom = virtual && customWidth != null && customHeight != null
        val (w, h) = if (custom) customWidth!! to customHeight!! else picture?.let { it.widthDp to it.heightDp } ?: (800.0 to 450.0)
        val turn = if (virtual) virtualDesktopTurn() else null
        return Payloads.viewport(w, h, streamFps(), scale = if (custom) 1.0 else null,
            fitSharedWindow = if (fit && !virtual) true else null,
            virtualDesktopTurn = turn, virtualDesktopCustom = if (virtual) custom else null)
    }

    /** The connection's first viewport. The fit flag stays off until the host advertises it. */
    private fun beginStream(s: Session) {
        if (session !== s) return
        val picture = streamView?.fitPicture()
        val payload = viewport(picture, fit = false)
        fitPicture = picture
        lastViewportWire = Json.write(payload)
        sessionLive = true
        discovery.setSessionActive(true)
        s.start(payload)
        // A list may already be in hand if it arrived while the first layout was pending.
        publishViewport()
    }

    /**
     * A later viewport. Kind 9 carries `fitSharedWindow` only for the paired session whose list
     * offered it, and only when the usable picture actually changed after that first fitted send.
     * For iTerm the viewport follows the available space above the software keyboard. A local
     * zoom, a different Mac, or a list from an earlier session does not get a fit.
     */
    private fun publishViewport() {
        if (!sessionLive) return
        val bound = session ?: return
        val callbackMac = current?.mac?.macID
        if (!sessionMac.isNullOrEmpty() && callbackMac != sessionMac) return
        val picture = streamView?.fitPicture() ?: return
        val list = if (listedSession === bound) windowList else null
        val paired = bound.target.pin != null && !bound.target.plain
        val fit = activeViewerMode == ViewerMode.WINDOWS && pendingViewerMode == null &&
            ScopedFit.mayFit(list, paired, sessionMac, fitLaunch, callbackMac, list?.launchID)
        if (fit && fitLaunch == null) fitLaunch = list?.launchID
        val virtual = list?.virtualDesktop == 1
        val turn = if (virtual) virtualDesktopTurn() else null
        val custom = virtual && virtualDesktopCustomWidth != null && virtualDesktopCustomHeight != null
        if (fitPicture == picture && fit == fitSent && virtualDesktopSent == virtual && turnSent == turn && customSent == custom
            && customWidthSent == virtualDesktopCustomWidth && customHeightSent == virtualDesktopCustomHeight) return
        val payload = viewport(picture, fit)
        val wire = Json.write(payload)
        if (wire == lastViewportWire) return
        lastViewportWire = wire
        fitPicture = picture
        fitSent = fit
        virtualDesktopSent = virtual
        turnSent = turn
        customSent = custom
        customWidthSent = virtualDesktopCustomWidth
        customHeightSent = virtualDesktopCustomHeight
        bound.viewport(payload)
    }

    /**
     * The host ack the session menu may show. The check is this value, never a local toggle.
     * Omitted unless this exact session is in front, paired, unlocked, and on the approved window.
     */
    private fun currentFrameRateOffer(): ScopedFrameRate? {
        val bound = session ?: return null
        val view = streamView ?: return null
        if (!sessionLive || bound.isEnded || stopped) return null
        val callbackMac = current?.mac?.macID
        if (!sessionMac.isNullOrEmpty() && callbackMac != sessionMac) return null
        val list = if (listedSession === bound) windowList else null
        return ScopedFrameRate.offer(
            list,
            paired = bound.target.pin != null && !bound.target.plain,
            foreground = inForeground,
            listedHere = listedSession === bound,
            switching = view.changingSharedWindow(),
            geometryReady = view.fitPicture() != null,
        )
    }

    /**
     * One kind 9 cadence command. Geometry is whatever the next cached viewport would send.
     * The command is not written into [lastViewportWire], so a later fit and a reconnect
     * stay geometry-only. The host ignores fit and fps on this message.
     */
    private fun sendFullFrameRate(rendered: ScopedFrameRate, full: Boolean) {
        val bound = session ?: return
        val view = streamView ?: return
        if (!sessionLive || bound.isEnded) return
        val callbackMac = current?.mac?.macID
        if (!sessionMac.isNullOrEmpty() && callbackMac != sessionMac) return
        if (listedSession !== bound) return
        val picture = view.fitPicture() ?: return
        val list = windowList
        val paired = bound.target.pin != null && !bound.target.plain
        val currentOffer = ScopedFrameRate.offer(
            list,
            paired = paired,
            foreground = inForeground && !stopped,
            listedHere = true,
            switching = view.changingSharedWindow(),
            geometryReady = true,
        )
        val fit = ScopedFit.mayFit(list, paired, sessionMac, fitLaunch, callbackMac, list?.launchID)
        val geometry = viewport(picture, fit)
        val payload = ScopedFrameRate.command(geometry, rendered, currentOffer, full) ?: return
        bound.viewport(payload)
    }

    /** Shows the sudo sheet and sends kind 220 back. A failure is a decline. The Mac password is not typed. */
    private fun presentApproval(bound: Session, frame: ByteArray) {
        val parsed = ApprovalCodec.parseFrame(frame) ?: return
        if (parsed.op != ApprovalOp.REQUEST) return
        val challenge = ApprovalCodec.parseApprove(parsed.body)
        if (challenge == null) {
            sendApproval(bound, ApprovalOp.DECLINE, parsed.requestID, ByteArray(0))
            return
        }
        val now = System.currentTimeMillis()
        if (approvalSheetOpen || !ApprovalPhone.maySign(challenge.issuedAt, challenge.expiresAt, now, challenge.nonce, approvalNonces)) {
            sendApproval(bound, ApprovalOp.DECLINE, parsed.requestID, ByteArray(0))
            return
        }
        val macID = current?.mac?.macID
        if (macID.isNullOrEmpty()) {
            sendApproval(bound, ApprovalOp.DECLINE, parsed.requestID, ByteArray(0))
            return
        }
        val spki = ApprovalKey.spki(macID)
        val comparison = if (spki != null) ApprovalCompare.code(parsed.body, spki) else "------"
        approvalSheetOpen = true
        SessionSheet.presentApproval(this, comparison, parsed.body, macID, work, onApprove = { signature ->
            approvalSheetOpen = false
            if (session !== bound) return@presentApproval
            if (signature.isEmpty()) sendApproval(bound, ApprovalOp.DECLINE, parsed.requestID, ByteArray(0))
            else sendApproval(bound, ApprovalOp.APPROVE, parsed.requestID, signature)
        }, onDecline = {
            approvalSheetOpen = false
            if (session !== bound) return@presentApproval
            sendApproval(bound, ApprovalOp.DECLINE, parsed.requestID, ByteArray(0))
        })
    }

    private fun sendApproval(bound: Session, op: ApprovalOp, id: ByteArray, body: ByteArray) {
        val frame = ApprovalCodec.encodeFrame(op, id, body) ?: return
        bound.send(Kind.APPROVAL, frame)
    }

    /** A session's events; its end counts only while it is still the current session. */
    private fun listenerFor(connectingTicket: Long, self: () -> Session) = object : SessionListener {
        private val signInSlots = Semaphore(4)
        private val pickerPreviewSlots = Semaphore(WindowPicker.MAX_CHOICES)
        override fun onConnected(session: Session) {
            if (session !== this@MainActivity.session) return
            mic?.setSessionActive(true)
            main.post { renderMic() }
        }
        override fun onWindowList(list: WindowList) {
            val bound = self()
            decoder.onWindowList(bound, list)
            revokeMicScope(bound, list)
            audio?.takeIf { it.session === bound }?.observe(list)
            main.post {
                if (session !== self()) return@post
                val previous = windowList
                listedSession = self()
                if (windowList?.scopedWindowSwitch != list.scopedWindowSwitch || list.locked == true || !list.sessionCheck) {
                    soundCheckDialog?.dismiss()
                }
                windowList = list
                if (!MacTerminal.offered(list) || (previous != null && previous.launchID != list.launchID) ||
                    (macTerminalPane?.persistent == true && !MacTerminal.persistent(list))) {
                    closeMacTerminal(hide = true)
                }
                syncMacTerminal()
                val previousScope = previous?.scopedWindowSwitch
                val scope = list.scopedWindowSwitch
                val scopedRebind = previousScope != null && scope != null && previousScope != scope
                if (previous != null && previous.launchID != list.launchID) stopPickerPreviews()
                if (previous != null && (previous.scopedWindow != list.scopedWindow || previous.active != list.active || scopedRebind)) {
                    menus.reset()
                    menuDialog?.dismiss()
                    streamView?.setRemoteMenusAvailable(false)
                }
                val previousMirror = MirrorCapture.from(previous)?.picture
                val currentMirror = MirrorCapture.from(list)?.picture
                val modeChanged = previousMirror == null && currentMirror == null &&
                    previous?.viewerModes?.generation != list.viewerModes?.generation
                val pictureReplaced = previous != null && (
                    previous.launchID != list.launchID || previous.scopedWindowSwitch != list.scopedWindowSwitch ||
                    modeChanged || previousMirror != currentMirror ||
                    previous.locked != list.locked || (previous.scopedWindow == true) != (list.scopedWindow == true))
                if (pictureReplaced) {
                    tileEpoch++
                    tileReel.replace()
                    thumbnails.clear()
                } else {
                    thumbnails.keys.retainAll(list.windows.map { it.id }.toSet())
                }
                syncTiles(list)
                if (list.scopedWindowSwitchFailed) dismissQuitConfirm() else retireQuitIfStale()
                directWindowAction?.let { if (!windowActionIsCurrent(it)) cancelWindowAction() }
                reconnectAttempt = 0
                val mirrorNote = list.viewerModes?.note?.takeIf {
                    activeViewerMode == ViewerMode.MIRROR && list.viewerModes?.active == ViewerMode.MIRROR.id &&
                        pendingViewerMode == null && pendingMirrorChange == null && pendingMirrorSpace == null &&
                        (previous?.viewerModes?.note != it || previous?.viewerModes?.generation != list.viewerModes?.generation)
                }
                onList(list)
                if (inForeground && activeViewerMode == ViewerMode.MIRROR && mirrorNote != null) tell(mirrorNote)
                restoreMacTerminal()
                if (list.scopedWindowSwitchFailed && inForeground) tell("Couldn’t switch to that window.")
                renderAudio()
                publishViewport()
            }
        }
        override fun onMacTerminal(event: MacTerminal.Event) {
            val bound = self()
            macTerminalPane?.takeIf { it.session === bound && session === bound }?.receive(event)
        }
        override fun onAudio(payload: ByteArray) {
            audio?.takeIf { it.session === self() }?.receive(payload)
        }
        override fun onScopedSlider(message: sill.protocol.ScopedSlider) {
            val bound = self()
            main.post { if (session === bound) streamView?.presentScopedSlider(message) }
        }
        override fun onScopedFieldFocus(hint: sill.protocol.ScopedFieldFocus) {
            val bound = self()
            main.post {
                if (session === bound && bound.scopedFieldFocusForPicture() == hint) streamView?.onScopedFieldFocus(hint)
            }
        }
        override fun onSessionCheck(status: SessionCheck) {
            val bound = self()
            main.post {
                if (!isSoundCheckCurrent(bound, status.scope)) return@post
                status.inputNotice?.let { streamView?.showSessionInputNotice(it) }
                if (status.microphoneResult != null) soundCheckReply?.invoke(bound, status)
            }
        }
        override fun onAudioFence() {
            val bound = self()
            revokeMicScope(bound, null)
            audio?.takeIf { it.session === bound }?.fence()
        }
        override fun onHostSettings(state: Map<String, Any?>) {
            if (session !== self()) return
            mic?.onHostSettings(state)
            main.post { renderMic() }
            val bitrate = PictureQuality.hostBitrate(state) ?: return
            val bound = self()
            main.post { if (session === bound) streamView?.pictureBitrate = bitrate }
        }
        override fun onParameterSets(sets: ParameterSets) = decoder.onParameterSets(self(), sets)
        override fun onFrame(payload: ByteArray, keyframe: Boolean, hostTimestamp: Double) {
            val bound = self()
            val picture = bound.windowList
            decoder.onFrame(bound, payload, keyframe)
            if (keyframe) main.post {
                val macID = sessionMac
                if (session === bound && listedSession === bound && bound.target.pin != null && !bound.target.plain &&
                    macID != null && picture === windowList) {
                    RecentSharedApp.confirmed(picture, paired = true)?.let { store.rememberSharedApp(macID, it) }
                }
            }
        }
        override fun onThumbnail(windowID: Long, jpeg: ByteArray) {
            val copy = jpeg.copyOf()
            val epoch = tileEpoch
            val bound = self()
            main.post {
                val list = windowList
                if (epoch != tileEpoch || session !== bound || !sessionPaired(bound) || !tilesForeground() ||
                    !HostScope.wholeHost(list) || list?.windows?.none { it.id == windowID } != false) return@post
                thumbnails[windowID] = copy
                syncTiles(list)
            }
        }
        override fun onSessionThumbnail(shot: SessionThumbnails.Shot) {
            val copy = SessionThumbnails.Shot(shot.scope, shot.windowID, shot.jpeg.copyOf())
            val epoch = tileEpoch
            val bound = self()
            main.post {
                if (epoch != tileEpoch || session !== bound) return@post
                if (!tileReel.offer(copy, windowList, sessionPaired(bound), tilesForeground())) return@post
                syncTiles(windowList)
            }
        }
        override fun onPickerPreview(shot: PickerPreviews.Shot) {
            if (!pickerPreviewSlots.tryAcquire()) return
            val bound = self()
            main.post {
                try {
                    if (pickerPreviewRequest?.owner !== bound || session !== bound ||
                        bound.pickerPreviewOffer != shot.offer) return@post
                    val now = SystemClock.uptimeMillis()
                    val previews = syncPickerPreviews(now) ?: return@post
                    if (previews.receive(shot)) {
                        val choices = windowChoice.choices(now)
                        val cards = previews.cardsFor(choices)
                        choiceDialog.updatePreviewCards(previews.offer, cards)
                    }
                } finally {
                    pickerPreviewSlots.release()
                }
            }
        }
        override fun onMacDock(message: MacDock.Message) {
            main.post {
                if (session !== self()) return@post
                receivedMacDock(message)
            }
        }
        override fun onAppIcon(bundleID: String, png: ByteArray) { icons[bundleID] = png }
        override fun onAppList(apps: List<AppInfo>) { this@MainActivity.apps = apps }
        override fun onClipboard(payload: ByteArray) {
            val copy = payload.copyOf()
            val bound = self()
            main.post { if (session === bound && canSendViewerInput()) writeIncomingClipboard(copy) }
        }
        override fun onMacMenu(payload: ByteArray) {
            val bound = self()
            val copy = payload.copyOf()
            main.post {
                if (session === bound) presentMenu(menus.receive(copy))
            }
        }
        override fun onScopedFieldEdit(payload: ByteArray) {
            val copy = payload.copyOf()
            val stamp = fieldStamp
            val bound = self()
            main.post {
                if (session !== bound || fieldStamp != stamp) return@post
                streamView?.onFieldAck(stamp, copy)
            }
        }
        override fun onInlineFieldEdit(ack: InlineField.Ack) {
            val bound = self()
            main.post {
                if (session === bound && fieldSession === bound) {
                    streamView?.onInlineFieldAck(fieldStamp, ack)
                }
            }
        }
        override fun onScreenSignIn(payload: ByteArray) {
            val bound = self()
            if (!signInSlots.tryAcquire()) {
                Log.w("AppShareSignIn", "Sign-in connection ended: RECEIVE_CAPACITY")
                bound.close()
                return
            }
            val copy = payload.copyOf()
            main.post {
                try {
                    if (session !== bound) return@post
                    signIn?.onWire(bound, copy)
                    syncSignIn()
                } finally {
                    signInSlots.release()
                }
            }
        }
        override fun onFileTransfer(payload: ByteArray) {
            val bound = self()
            val copy = payload.copyOf()
            main.post {
                if (session !== bound) return@post
                if (!galaxyUpdate.onWire(bound, copy)) fileTransfer.onWire(bound, copy)
            }
        }
        override fun onApproval(frame: ByteArray) {
            val bound = self()
            val copy = frame.copyOf()
            main.post {
                if (session !== bound) return@post
                presentApproval(bound, copy)
            }
        }
        override fun onPong(payload: ByteArray) {
            val copy = payload.copyOf()
            val bound = self()
            main.post {
                if (session !== bound || !canSendViewerInput() || windowList?.scopedWindow == true) return@post
                clipboard.pasteRightAway = store.pasteRightAway
                if (clipboard.onPong(copy, nowSeconds(), bound.worstRttMs)) {
                    schedulePasteV()
                }
            }
        }
        override fun onEnded(goodbye: Goodbye?, error: Throwable?) {
            val bound = self()
            revokeMicScope(bound, null)
            audio?.takeIf { it.session === bound }?.close()
            main.post {
                if (session === self()) {
                    mic?.setSessionActive(false)
                    sessionEnded(goodbye, error)
                } else if (connectPending && connectingTicket == connectionGeneration) {
                    invalidateConnection()
                    sessionEnded(goodbye, error)
                }
            }
        }
    }

    private fun sessionEnded(goodbye: Goodbye?, error: Throwable?) {
        val now = SystemClock.uptimeMillis()
        val refreshNearby = sessionLive && inForeground && !stopped
        val ending = if (userEnded) WindowChoice.Ending.Stop
            else if (goodbye != null) windowChoice.onGoodbye(goodbye.reason, now)
            else windowChoice.onSocketFailure(now)
        releaseBridge()
        val revoked = error is Session.Refused ||
            goodbye?.reason == Goodbye.REMOVED || goodbye?.reason == Goodbye.PAIRING_REQUIRED
        if (revoked) hideMacTerminalIntent()
        if (::galaxyUpdate.isInitialized) galaxyUpdate.onSessionChanged(null)
        if (::fileTransfer.isInitialized) fileTransfer.onSessionChanged(null, revoked = revoked)
        val c = current
        viewerModeResume = if (!revoked && !userEnded) {
            activeViewerMode?.let { mode -> c?.mac?.let { it to mode } }
        } else null
        noteSession(null)
        bindFieldSession(null)
        if (userEnded) return
        // If Android froze or dropped the socket during the 5-minute background hold (or EOF arrived
        // right as we unfroze on foreground return), keep the stream screen and seamlessly reconnect
        // so the Mac's 5-minute background hold resumes the exact same shared app.
        val inBgHold = !inForeground && backgroundHoldSince > 0L
        val inResumeGrace = inForeground && SystemClock.elapsedRealtime() < resumeGraceUntil
        if ((inBgHold || inResumeGrace) && error !is Session.Refused &&
            (goodbye == null || (goodbye.reason != Goodbye.REMOVED && goodbye.reason != Goodbye.PAIRING_REQUIRED))) {
            if (inBgHold) {
                resumeOnStart = routeLookup == null
            } else {
                resumeGraceUntil = 0L
                c?.let { conn ->
                    if (conn.nodeId == null) {
                        resumeLan(conn, restartIfMissing = true, goodbyeReason = goodbye?.reason)
                    } else if (!autoHold) {
                        reconnectAttempt = maxOf(1, reconnectAttempt)
                        if (refreshNearby && localReconnectTarget(conn, first = false) == null) {
                            setStatus("Reconnecting to ${conn.name}…")
                            discovery.restart()
                        }
                        scheduleReconnect()
                    }
                }
            }
            return
        }
        when (ending) {
            is WindowChoice.Ending.Switch -> {
                clearLiveHandles()
                beginSwitch(ending.pin, ending.untilMs)
                return
            }
            is WindowChoice.Ending.RetrySame -> {
                clearLiveHandles()
                beginSwitch(ending.pin, ending.untilMs)
                return
            }
            is WindowChoice.Ending.Stop -> {
                closeChooser()
                streamView?.showSwitching(false)
                showConnect()
                val name = c?.name ?: "The Mac"
                if (error is Session.Refused) {
                    holdReconnect()
                    setStatus("$name refused this phone. Check Paired Devices on the Mac before trying again.")
                    return
                }
                if (goodbye != null) {
                    if (goodbye.reason == Goodbye.REMOVED || goodbye.reason == Goodbye.PAIRING_REQUIRED) c?.mac?.let {
                        if (store.selectedMacID == it.macID) store.selectedMacID = null
                        store.forget(it.macID)
                        renderList()
                    }
                    holdReconnect()
                    val words = when (goodbye.reason) {
                        Goodbye.WINDOW_SWITCH, Goodbye.SIBLING_FOLLOW -> "$name closed the connection."
                        else -> goodbye.describe(name, "phone").first
                    }
                    setStatus(words)
                    return
                }
                holdReconnect()
                setStatus("Lost the connection to $name.")
                return
            }
            is WindowChoice.Ending.Continue -> Unit
        }
        showConnect()
        val name = c?.name ?: "The Mac"
        if (error is Session.Refused) {
            holdReconnect()
            setStatus("$name refused this phone. Check Paired Devices on the Mac before trying again.")
            return
        }
        if (goodbye != null) {
            val (words, again) = goodbye.describe(name, "phone")
            if (goodbye.reason == Goodbye.REMOVED || goodbye.reason == Goodbye.PAIRING_REQUIRED) c?.mac?.let {
                if (store.selectedMacID == it.macID) store.selectedMacID = null
                store.forget(it.macID)
                renderList()
            }
            val refused = goodbye.reason == Goodbye.BUSY && c?.nodeId != null
            setStatus(if (refused) "$name has too many devices connected. Try again later." else words)
            if (again && !refused && c != null) {
                reconnectAttempt = maxOf(1, reconnectAttempt)
                if (refreshNearby) discovery.restart()
                scheduleReconnect()
                setStatus(words)
            } else {
                holdReconnect()
                if (goodbye.reason == Goodbye.QUIT && c != null && c.nodeId == null) waitForRegistration(c)
            }
            return
        }
        Log.w(TAG, "session ended: $error")
        if (c != null) {
            // A paused or outdated LAN browser must resolve routes before the first reconnect.
            reconnectAttempt = maxOf(1, reconnectAttempt)
            setStatus("Lost the connection to $name. Reconnecting…")
            if (refreshNearby) discovery.restart()
            scheduleReconnect()
        }
    }

    private fun resumeLan(c: Connection, restartIfMissing: Boolean, goodbyeReason: String? = null) {
        // Resolve before restart(): it publishes an empty list synchronously. On live
        // foreground return, the browser may still have been suppressed by sessionActive.
        val resume = DiscoveryRetry.planLanResume(
            autoHold, userEnded, goodbyeReason, localReconnectTarget(c, first = false), reconnectAttempt,
        ) ?: return
        if (resume.clearUserEnded) userEnded = false
        reconnectAttempt = resume.attempt
        val target = resume.target
        if (target != null) {
            startSession(c.copy(target = target), retry = true, networkFallback = c.mac != null)
        } else {
            setStatus("Reconnecting to ${c.name}…")
            if (resume.refreshDiscovery && restartIfMissing) discovery.restart()
            scheduleReconnect()
        }
    }

    /** Connects again when [c]'s Mac registers anew (Sill opened again: a new recognition tag). */
    private fun waitForRegistration(c: Connection) {
        if (c.mac == null) return
        waitingFor = c
        waitingTag = found.firstOrNull { matchPaired(it, listOf(c.mac)) != null }?.tag
    }

    private fun reconnectIfRegistered() {
        val c = waitingFor ?: return
        if (session != null || busy || stopped) return
        val row = found.firstOrNull { matchPaired(it, listOf(c.mac!!)) != null } ?: return
        if (row.tag == waitingTag) return
        waitingFor = null
        startSession(c.copy(target = Target(row.host, row.port, c.mac!!.fingerprint)))
    }

    private fun resumeEmbeddedIfReady() {
        if (windowChoice.handoffPin != null) return
        val c = current ?: return
        if (reconnectAttempt > 0 && c.nodeId != null && embeddedReady(c)) scheduleReconnect()
    }

    /** Dial again while foregrounded after 1, 2, 4, 8 and then 15 s, with jitter. */
    private fun scheduleReconnect() {
        if (windowChoice.handoffPin != null) return
        val c = current ?: return
        if (!inForeground || stopped || busy || session != null || userEnded || autoHold || reconnectRunnable != null) return
        if (reconnectAttempt == 0) return
        if (c.nodeId != null && !embeddedReady(c) && localReconnectTarget(c, reconnectAttempt == 1) == null) {
            setStatus("Waiting for ${c.name}…")
            return
        }
        val delay = AppShareRoute.reconnectDelay(reconnectAttempt, kotlin.random.Random.nextDouble(-1.0, 1.0))
        setStatus("Reconnecting to ${c.name}…")
        val r = Runnable {
            reconnectRunnable = null
            if (!inForeground || stopped || busy || session != null || userEnded || autoHold || current !== c) return@Runnable
            if (c.mac != null && store.pairedMacs().none { it.macID == c.mac.macID && it.fingerprint.contentEquals(c.mac.fingerprint) }) {
                holdReconnect()
                return@Runnable
            }
            val local = localReconnectTarget(c, reconnectAttempt == 1)
            if (local == null && c.nodeId != null && !embeddedReady(c)) return@Runnable
            reconnectAttempt = minOf(reconnectAttempt + 1, 5)
            val next = if (local == null) c else c.copy(target = local, nodeId = null)
            startSession(next, retry = true, networkFallback = c.mac != null)
        }
        reconnectRunnable = r
        main.postDelayed(r, delay)
    }

    private fun cancelReconnect() {
        reconnectRunnable?.let { main.removeCallbacks(it) }
        reconnectRunnable = null
    }

    private fun holdReconnect() {
        autoHold = true
        cancelReconnect()
        reconnectAttempt = 0
        resumeOnStart = false
        waitingFor = null
    }

    private fun invalidateConnection() {
        connectionGeneration++
        routeLookup = null
        if (connectPending) {
            connectPending = false
            busy = false
        }
        for (handle in pendingBridges) {
            if (pendingBridges.remove(handle)) hub.release(handle)
        }
    }

    private fun endSession(byUser: Boolean, quiet: Boolean = false, notifyHost: Boolean = byUser) {
        cancelBackgroundHold()
        if (byUser) {
            resumeOnStart = false
            viewerModeResume = null
        }
        userEnded = true
        clearPendingNetwork()
        stopWindowSwitch()
        invalidateConnection()
        cancelReconnect()
        reconnectAttempt = 0
        stopMic()
        detachAudio()
        releaseSignIn(ScreenSignInLink.Cause.CANCEL)
        if (byUser && session == null) current?.mac?.let(::savedMac)?.let(store::hideTerminalSession)
        closeMacTerminal(hide = byUser)
        releaseBridge()
        if (notifyHost) session?.closeWithGoodbye("disconnect") else session?.close()
        noteSession(null)
        bindFieldSession(null)
        showConnect()
        if (byUser) {
            holdReconnect()
            autoTried = null
            current = null
            setStatus(null)
        }
        if (quiet) setStatus(null)
    }

    private fun confirmDisconnect() {
        if (disconnectDialog != null) return
        val view = streamView ?: return
        val owner = session
        val dialog = AlertDialog.Builder(this)
            .setTitle(getString(R.string.viewer_mode_disconnect_title, current?.name ?: "the Mac"))
            .setPositiveButton(getString(R.string.viewer_mode_disconnect)) { _, _ ->
                if (streamView === view && session === owner) endSession(byUser = true)
            }
            .setNegativeButton(getString(R.string.viewer_mode_disconnect_cancel), null)
            .create()
        disconnectDialog = dialog
        dialog.setOnDismissListener { if (disconnectDialog === dialog) disconnectDialog = null }
        GalaxyChrome.show(dialog, sheet = true, anchor = window.decorView, workspace = ::dialogWorkspace)
    }

    // ---------------------------------------------------------------- Screens

    private fun offeredViewerModes(list: WindowList?) = offeredViewerModes(list, sessionPaired(session), sawViewerModes)

    private fun renderViewerMode() {
        val view = streamView ?: return
        val list = windowList.takeIf { session != null && listedSession === session }
        val locked = list?.locked == true || list?.offConsole == true
        val offered = offeredViewerModes(list)
        val note = viewerModeNote ?: list?.viewerModes?.note ?: when {
            locked -> getString(R.string.viewer_mode_unlock)
            list == null -> getString(R.string.viewer_mode_checking)
            offered.isEmpty() -> getString(R.string.viewer_mode_no_views)
            startModeTerminal -> getString(R.string.viewer_mode_opening, getText(ViewerMode.TERMINAL.title))
            else -> null
        }
        view.setViewerModePresentation(
            ViewerModeChoices(activeViewerMode, offered, pendingViewerMode?.mode, note),
            landing = !locked && (activeViewerMode == null ||
                (activeViewerMode == ViewerMode.TERMINAL && macTerminalPane == null)),
        )
        val gallery = mirrorGalleryAllowed(list)
        val presented = isViewerMirror(list) && session?.let { owner ->
            MirrorCapture.from(list)?.let { decoder.hasPresentedMirrorPicture(owner, it.picture) }
        } == true
        view.setViewerMirror(
            list?.viewerModes?.mirrorPictureScope?.takeIf { isViewerMirror(list) },
            gallery = gallery,
            presented = presented,
        )
        val mirror = list?.viewerModes?.mirror?.takeIf { isViewerMirror(list) }
        val grant = mirrorGrant?.takeIf { it.bound === session && it.capture == MirrorCapture.from(list) }
        view.setMirrorControls(
            mirror?.copy(controlScope = grant?.capture?.controlScope),
            pending = pendingMirrorChange != null || pendingViewerMode != null,
            inputEnabled = mirror?.inputPaused == false && pendingMirrorSpace == null && pendingMirrorWorkspace == null &&
                grant?.let(::presentsMirrorGrant) == true,
            hostControlActive = mirror?.controlScope != null,
            spacePending = pendingMirrorSpace != null || pendingMirrorWorkspace != null,
            overviewCloseAvailable = mirror?.inputPaused == true && pendingViewerMode == null &&
                pendingMirrorChange == null && closingMirrorOverview == null && grant?.let(::presentsMirrorGrant) == true,
        )
    }

    private fun clearPendingViewerMode() {
        val pending = pendingViewerMode ?: return
        main.removeCallbacks(pending.timeout)
        pendingViewerMode = null
        macTerminalPane?.setInputForeground(inForeground && signInForeground)
    }

    private fun activateViewerMode(mode: ViewerMode) {
        val changed = activeViewerMode != mode
        if (changed) clearMirrorControl()
        activeViewerMode = mode
        automaticMirrorControlBlocked = false
        viewerModeNote = null
        if (changed) {
            closeChooser()
            dismissMacDockCopies()
        }
        if (mode == ViewerMode.TERMINAL) {
            startModeTerminal = macTerminalPane == null
            main.post { restoreMacTerminal() }
        } else {
            startModeTerminal = false
            closeMacTerminal()
        }
        syncViewerClipboard()
        syncTiles(windowList)
        renderViewerMode()
    }

    private fun chooseViewerMode(mode: ViewerMode) {
        val bound = session ?: return
        val list = windowList ?: return
        if (!inForeground || stopped || bound.windowList !== list || pendingViewerMode != null ||
            pendingMirrorChange != null || windowChoice.handoffPin != null ||
            mode !in offeredViewerModes(list)) return
        viewerModeResume = null
        val state = list.viewerModes
        if (state == null || viewerModeAcknowledged(mode, list)) {
            activateViewerMode(mode)
            syncMirrorControl(list)
            renderViewerMode()
            val now = SystemClock.uptimeMillis()
            windowChoice.observe(list, now, current?.mac != null, current?.mac?.macID,
                mirrorGallery = mirrorGalleryAllowed(list))
            syncPickerChrome()
            syncPickerSurface(now)
            maybeRequestCatalog(now)
            return
        }
        val leavingAutomaticMirror = state.mirror?.automaticControl == true
        if (leavingAutomaticMirror) {
            clearMirrorControl()
            automaticMirrorControlBlocked = true
        }
        if (!bound.requestViewerMode(mode.id, state)) {
            viewerModeNote = getString(R.string.viewer_mode_failed)
            tell(viewerModeNote.orEmpty())
            renderViewerMode()
            return
        }
        val timeout = Runnable {
            if (session !== bound || pendingViewerMode?.mode != mode) return@Runnable
            clearPendingViewerMode()
            windowList?.takeIf { listedSession === bound }?.let(::syncViewerMode)
            viewerModeNote = getString(R.string.viewer_mode_timeout)
            if (inForeground) tell(viewerModeNote.orEmpty())
            renderViewerMode()
        }
        pendingViewerMode = PendingViewerMode(mode, state, timeout)
        if (!leavingAutomaticMirror) clearMirrorControl()
        pasteV?.let { main.removeCallbacks(it) }
        pasteV = null
        clipboard.disconnect()
        viewerModeNote = null
        macTerminalPane?.setInputForeground(false)
        streamView?.stopGestures()
        windowChoice.clearOutstandingInput()
        closeChooser()
        main.postDelayed(timeout, VIEWER_MODE_TIMEOUT_MS)
        renderViewerMode()
    }

    private fun syncViewerMode(list: WindowList) {
        val state = list.viewerModes
        if (state != null) sawViewerModes = true
        if (list.locked == true || list.offConsole == true) {
            clearPendingViewerMode()
            clearMirrorControl()
            if (activeViewerMode == ViewerMode.MIRROR) activeViewerMode = null
            renderViewerMode()
            return
        }
        if (session?.windowList !== list) return
        val pending = pendingViewerMode
        pendingMirrorFocus?.let { focus ->
            if (focus.bound !== session || activeViewerMode != ViewerMode.MIRROR || !focus.wait.retain(list)) {
                val replacement = MirrorCapture.from(list)
                if (focus.bound === session && activeViewerMode == ViewerMode.MIRROR && state?.note == null &&
                    replacement != null && replacement.launchID == focus.wait.before.launchID &&
                    focus.bound.admitsViewerMirrorControl(list)) {
                    mirrorGrant = MirrorGrant(focus.bound, replacement)
                }
                clearPendingMirrorFocus()
            }
        }
        val focusingDisplay = pendingMirrorFocus?.wait?.waiting == true
        val switchingDisplay = pendingMirrorChange?.awaitingDisplay(list) == true
        if (pending != null && viewerModeAcknowledged(pending.mode, list)) {
            clearPendingViewerMode()
            activateViewerMode(pending.mode)
        } else if (pending != null && state != null &&
            (pending.mode.id !in state.offered || (state != pending.offer && state.note != null))) {
            clearPendingViewerMode()
            viewerModeNote = state.note ?: getString(R.string.viewer_mode_failed)
            if (inForeground) tell(viewerModeNote.orEmpty())
        } else if (pending == null && !switchingDisplay && !focusingDisplay && sawViewerModes &&
            activeViewerMode?.let { !viewerModeAcknowledged(it, list, requireForeground = false) } == true) {
            clearMirrorControl()
            activeViewerMode = null
            startModeTerminal = false
            closeChooser()
            closeMacTerminal()
        }
        if (!switchingDisplay && !focusingDisplay) syncMirrorControl(list)
        val resume = viewerModeResume
        if (resume != null && activeViewerMode == null && inForeground && sessionPaired(session)) {
            viewerModeResume = null
            val expected = resume.first
            val peer = current?.mac
            if (peer?.macID == expected.macID && peer.fingerprint.contentEquals(expected.fingerprint) &&
                resume.second in offeredViewerModes(list)) chooseViewerMode(resume.second)
        }
        renderViewerMode()
    }

    private fun clearPendingMirrorChange() {
        pendingMirrorChange?.let { main.removeCallbacks(it.timeout) }
        pendingMirrorChange = null
    }

    private fun clearPendingMirrorFocus() {
        pendingMirrorFocus?.let { main.removeCallbacks(it.timeout) }
        pendingMirrorFocus = null
    }

    private fun clearMirrorControl(resetAutomatic: Boolean = true, keepDisplayChange: Boolean = false) {
        clearPendingMirrorFocus()
        clearPendingMirrorWorkspace()
        mirrorGrant = null
        if (!keepDisplayChange) clearPendingMirrorChange()
        clearPendingMirrorSpace()
        clearClosingMirrorOverview()
        if (resetAutomatic) {
            automaticMirrorRearm = null
            automaticMirrorControlBlocked = false
        }
    }

    private fun clearPendingMirrorSpace() {
        pendingMirrorSpace?.let { main.removeCallbacks(it.timeout) }
        pendingMirrorSpace = null
    }

    private fun clearPendingMirrorWorkspace() {
        pendingMirrorWorkspace?.let { main.removeCallbacks(it.timeout) }
        pendingMirrorWorkspace = null
    }

    private fun clearClosingMirrorOverview() {
        closingMirrorOverview?.let { main.removeCallbacks(it) }
        closingMirrorOverview = null
    }

    private fun syncMirrorControl(list: WindowList) {
        if (!signInForeground || !inForeground || stopped || pendingViewerMode != null) return
        val bound = session
        val state = list.viewerModes
        val capture = MirrorCapture.from(list)
        val mirror = state?.mirror
        if (bound == null || bound.windowList !== list) return
        if (!isViewerMirror(list) || mirror == null || capture == null) {
            clearMirrorControl(resetAutomatic = activeViewerMode != ViewerMode.MIRROR)
            return
        }
        val pending = pendingMirrorChange
        if (pending != null) {
            if (pending.bound !== bound || capture.launchID != pending.before.launchID) {
                clearPendingMirrorChange()
                return
            }
            if (capture.acknowledges(pending.before, pending.display, pending.control)) {
                clearPendingMirrorChange()
                automaticMirrorControlBlocked = false
                if (pending.control == true && bound.admitsViewerMirrorControl(list)) mirrorGrant = MirrorGrant(bound, capture)
            } else {
                if (mirror.displays.none { it.id == pending.display } || (pending.control == true && !mirror.canControl) ||
                    (state != pending.offer && state.note != null)) {
                    clearPendingMirrorChange()
                    if (pending.display != pending.before.display) {
                        recoverAutomaticMirrorControl(bound, pending.before.launchID)
                    }
                    tell(state.note ?: getString(R.string.viewer_mirror_request_failed))
                } else return
            }
        }
        mirrorGrant?.let { grant ->
            if (grant.bound !== bound || !grant.capture.sameControlGrant(capture)) mirrorGrant = null
            else if (grant.capture != capture) mirrorGrant = MirrorGrant(bound, capture)
        }
        if (mirror.automaticControl && !automaticMirrorControlBlocked) {
            val selected = capture.launchID to capture.display
            when {
                bound.admitsViewerMirrorControl(list) -> {
                    if (mirrorGrant == null) mirrorGrant = MirrorGrant(bound, capture)
                    automaticMirrorRearm = null
                }
                !mirror.canControl -> automaticMirrorRearm = selected
                mirror.controlScope == null && !mirror.inputPaused && automaticMirrorRearm == selected -> {
                    // Wait for any retired scope to disappear, then try once per foreground or permission return.
                    automaticMirrorRearm = null
                    requestMirrorChange(control = true)
                }
            }
        }
        pendingMirrorSpace?.let { pending ->
            val actual = mirror.spaces
            if (actual?.current == pending.id || mirrorGrant == null || actual != pending.offer || mirror.inputPaused ||
                (state.note != null && state.note != pending.note)) clearPendingMirrorSpace()
        }
        pendingMirrorWorkspace?.let { pending ->
            val target = mirror.workspaces?.displays?.singleOrNull { it.display == pending.display }
            if (pending.bound !== bound || target == null || pending.id !in target.ids ||
                mirror.workspaces?.revision != pending.revision ||
                mirror.display == pending.display && target.current == pending.id ||
                state.note != null && state.note != pending.previousNote) {
                clearPendingMirrorWorkspace()
            } else {
                pending.previousNote = state.note
            }
        }
        if (mirrorGrant == null || !mirror.inputPaused) clearClosingMirrorOverview()
    }

    private fun recoverAutomaticMirrorControl(bound: Session, launch: String?) {
        val list = bound.windowList ?: return
        val current = MirrorCapture.from(list) ?: return
        if (bound !== session || activeViewerMode != ViewerMode.MIRROR ||
            current.launchID != launch || list.viewerModes?.mirror?.automaticControl != true) return
        automaticMirrorRearm = current.launchID to current.display
        automaticMirrorControlBlocked = false
    }

    private fun requestMirrorChange(display: String? = null, control: Boolean? = null) {
        val bound = session ?: return
        val list = windowList ?: return
        val state = list.viewerModes ?: return
        val mirror = state.mirror ?: return
        val capture = MirrorCapture.from(list) ?: return
        val target = display ?: mirror.display
        val requestedControl = if (mirror.automaticControl) control else control ?: false
        if (!signInForeground || !inForeground || stopped || pendingViewerMode != null || pendingMirrorChange != null ||
            !isViewerMirror(list) || mirror.displays.none { it.id == target } ||
            (requestedControl == true && !mirror.canControl) || (display != null && display == mirror.display)) return

        // A switch or Stop disarms local input immediately, even if the host cannot confirm it.
        clearPendingMirrorFocus()
        mirrorGrant = null
        if (display != null && mirror.automaticControl) {
            automaticMirrorRearm = null
            automaticMirrorControlBlocked = true
        }
        clearPendingMirrorSpace()
        clearClosingMirrorOverview()
        closeChooser()
        if (!bound.requestViewerMode(ViewerMode.MIRROR.id, state, display = target, control = requestedControl)) {
            if (display != null) recoverAutomaticMirrorControl(bound, capture.launchID)
            tell(getString(R.string.viewer_mirror_request_failed))
            renderViewerMode()
            return
        }
        val timeout = Runnable {
            if (pendingMirrorChange?.offer !== state) return@Runnable
            clearPendingMirrorChange()
            if (target != capture.display) recoverAutomaticMirrorControl(bound, capture.launchID)
            windowList?.let(::syncViewerMode)
            if (inForeground) tell(getString(R.string.viewer_mirror_request_timeout))
        }
        pendingMirrorChange = PendingMirrorChange(bound, state, capture, target, requestedControl, timeout)
        main.postDelayed(timeout, VIEWER_MODE_TIMEOUT_MS)
        renderViewerMode()
    }

    private fun focusMirrorWindow(id: String, offer: String) {
        val now = SystemClock.uptimeMillis()
        val choice = windowChoice.choices(now).firstOrNull { it.id == id && it.mirrorFocusable == true }
        if (windowList?.windowPicker?.supportsMirrorFocus != true || choice == null) {
            tell(getString(R.string.viewer_mirror_window_unavailable))
            return
        }
        val grant = currentMirrorInputGrant() ?: run {
            tell(getString(R.string.viewer_mirror_focus_needs_control))
            return
        }
        val state = windowList?.viewerModes ?: return
        if (windowChoice.offer(now) != offer || windowChoice.phase(now) != WindowPicker.Phase.READY) return
        if (grant.bound.focusViewerMirrorWindow(state, offer, choice) {
                val current = SystemClock.uptimeMillis()
                presentsMirrorGrant(grant) && windowChoice.offer(current) == offer &&
                    windowChoice.choices(current).any { it == choice }
            }) {
            clearPendingMirrorFocus()
            val wait = MirrorFocusWait(grant.capture)
            val timeout = Runnable {
                val focus = pendingMirrorFocus?.takeIf { it.bound === grant.bound && it.wait === wait }
                    ?: return@Runnable
                clearPendingMirrorFocus()
                windowList?.takeIf { listedSession === grant.bound && session === grant.bound }?.let(::syncViewerMode)
                if (focus.wait.waiting && inForeground && activeViewerMode != ViewerMode.MIRROR) {
                    tell(getString(R.string.viewer_mirror_request_timeout))
                }
            }
            pendingMirrorFocus = PendingMirrorFocus(grant.bound, wait, timeout)
            main.postDelayed(timeout, VIEWER_MODE_TIMEOUT_MS)
            dismissPickerInput()
        }
    }

    private fun sendMirrorGesture(gesture: String) {
        if (streamView?.mirrorViewerInputSuspended == true) return
        val grant = currentMirrorInputGrant() ?: return
        val state = windowList?.viewerModes ?: return
        grant.bound.sendViewerMirrorGesture(state, gesture) { presentsMirrorGrant(grant) }
    }

    private fun sendMirrorInput(events: List<Map<String, Any?>>): Boolean {
        if (streamView?.mirrorViewerInputSuspended == true) return false
        val grant = currentMirrorInputGrant() ?: return false
        val state = windowList?.viewerModes ?: return false
        return grant.bound.sendViewerMirrorInput(state, events) { presentsMirrorGrant(grant) }
    }

    private fun currentMirrorInputGrant(requiresPaused: Boolean = false): MirrorGrant? {
        val grant = mirrorGrant ?: return null
        val list = windowList ?: return null
        return grant.takeIf {
            inForeground && !stopped && pendingViewerMode == null && pendingMirrorChange == null &&
                pendingMirrorSpace == null && pendingMirrorWorkspace == null && isViewerMirror(list) && list.viewerModes?.mirror?.inputPaused == requiresPaused &&
                MirrorCapture.from(list) == grant.capture
        }
    }

    private fun presentsMirrorGrant(grant: MirrorGrant): Boolean =
        mirrorGrant === grant && session === grant.bound && decoder.hasPresentedMirrorFrame(grant.bound, grant.capture)

    private fun selectMirrorSpace(offer: ViewerModes.Spaces, id: String) {
        val grant = currentMirrorInputGrant() ?: return
        val state = windowList?.viewerModes ?: return
        if (state.mirror?.spaces != offer || offer.current == id || id !in offer.ids) return
        if (!grant.bound.selectViewerMirrorSpace(state, id) { presentsMirrorGrant(grant) }) return
        // Earlier input finishes on the same writer before the Space switch. New input stays off until its reply.
        val timeout = Runnable {
            clearPendingMirrorSpace()
            if (inForeground) tell(getString(R.string.viewer_mirror_space_timeout))
            renderViewerMode()
        }
        pendingMirrorSpace = PendingMirrorSpace(offer, id, state.note, timeout)
        closeChooser()
        main.postDelayed(timeout, VIEWER_MODE_TIMEOUT_MS)
        renderViewerMode()
    }

    private fun selectMirrorWorkspace(offer: ViewerModes.Workspaces, display: String, id: String) {
        val grant = currentMirrorInputGrant() ?: return
        val state = windowList?.viewerModes ?: return
        if (state.mirror?.workspaces != offer) return
        if (!grant.bound.selectViewerMirrorWorkspace(state, display, id, offer.revision) { presentsMirrorGrant(grant) }) return
        val timeout = Runnable {
            clearPendingMirrorWorkspace()
            clearPendingMirrorFocus()
            windowList?.takeIf { session === grant.bound && listedSession === grant.bound }?.let(::syncViewerMode)
            if (inForeground) tell(getString(R.string.viewer_mirror_space_timeout))
            renderViewerMode()
        }
        pendingMirrorWorkspace = PendingMirrorWorkspace(grant.bound, display, id, offer.revision, state.note, timeout)
        if (display != grant.capture.display) {
            clearPendingMirrorFocus()
            val wait = MirrorFocusWait(grant.capture)
            val focusTimeout = Runnable { clearPendingMirrorFocus() }
            pendingMirrorFocus = PendingMirrorFocus(grant.bound, wait, focusTimeout)
            main.postDelayed(focusTimeout, VIEWER_MODE_TIMEOUT_MS)
        }
        main.postDelayed(timeout, VIEWER_MODE_TIMEOUT_MS)
        dismissPickerInput()
        renderViewerMode()
    }

    private fun closeMirrorOverview() {
        if (closingMirrorOverview != null) return
        val grant = currentMirrorInputGrant(requiresPaused = true) ?: return
        val state = windowList?.viewerModes ?: return
        if (!grant.bound.closeViewerMirrorOverview(state) { presentsMirrorGrant(grant) }) return
        closingMirrorOverview = Runnable {
            clearClosingMirrorOverview()
            if (inForeground) tell(getString(R.string.viewer_mirror_overview_timeout))
            renderViewerMode()
        }.also { main.postDelayed(it, VIEWER_MODE_TIMEOUT_MS) }
        renderViewerMode()
    }

    private fun canSendViewerInput(): Boolean {
        val bound = session ?: return false
        val list = windowList ?: return false
        return inForeground && !stopped && sessionPaired(bound) && !bound.isEnded && bound.windowList === list &&
            permitsAppWindowInput(activeViewerMode, list, pendingViewerMode != null, sawViewerModes)
    }

    private fun viewerModeAcknowledged(mode: ViewerMode, list: WindowList, requireForeground: Boolean = true): Boolean =
        list.scopedWindow == true && list.viewerModes?.active == mode.id &&
            (mode != ViewerMode.MIRROR || (list.active == Source.Desktop &&
                (!requireForeground || session?.admitsViewerMirror(list) == true)))

    private fun isViewerMirror(list: WindowList?): Boolean =
        activeViewerMode == ViewerMode.MIRROR && session?.admitsViewerMirror(list) == true

    private fun mirrorGalleryAllowed(list: WindowList? = windowList): Boolean =
        pendingViewerMode == null && pendingMirrorChange == null && pendingMirrorSpace == null &&
            isViewerMirror(list) && list?.windowPicker != null

    private fun sendPictureQuality(bitrate: Int) {
        val bound = session ?: return
        val list = windowList ?: return
        if (bound.isEnded || (list.scopedWindow == true && !isViewerMirror(list))) return
        val body = PictureQuality.change(pictureQualityToken + 1, bitrate) ?: return
        pictureQualityToken = body.getValue("token")
        bound.sendJson(Kind.CHANGE_SETTINGS, body)
        streamView?.pictureBitrate = bitrate
    }

    private fun showStream() {
        if (streamView != null) return
        val sv = StreamView(
            this,
            send = { e ->
                if (canSendViewerInput()) session?.input(e, windowList?.scopedWindowSwitch)
                else sendMirrorInput(listOf(e))
            },
            onWindows = { pickWindow() },
            onDisconnect = { confirmDisconnect() },
            onMenus = { openMenus() },
            onPaste = { pasteFromDevice() },
            onClipboardShareChanged = { enabled ->
                clipboard.setShare(enabled, nowSeconds())?.let { session?.send(Kind.CLIPBOARD, it) }
            },
            onSoundCheck = ::checkSessionSound,
            onAppAudio = ::setAppAudio,
            onVoiceChat = { grant, on -> if (on) startVoiceChat(grant) else stopVoiceChat() },
            iconForApp = { bundle -> icons[bundle]?.let { BitmapFactory.decodeByteArray(it, 0, it.size) } },
        )
        sv.onVirtualDesktopCustom = ::setVirtualDesktopCustom
        sv.onUpdateFromMac = galaxyUpdate::check
        sv.onCloseWindow = { list, stamp -> requestWindowAction(list, stamp, quit = false) }
        sv.onQuitApp = { list, stamp -> requestWindowAction(list, stamp, quit = true) }
        sv.onSwitchWindow = { expected, id ->
            val bound = session
            canSendViewerInput() && inForeground && bound != null && listedSession === bound &&
                bound.selectScopedWindow(expected, id)
        }
        sv.onSiblingWindowPreviews = { expected, enabled ->
            val bound = session
            if (inForeground && bound != null && listedSession === bound) {
                bound.setSiblingWindowPreviews(expected, enabled)
            }
        }
        sv.localPairedDesktop = localPairedDesktop()
        sv.setTileJpegs(currentTileJpegs(windowList))
        sv.onSelectSource = selectSource@{ source ->
            val list = windowList ?: return@selectSource
            if (!canSendViewerInput() || !localPairedDesktop() || !HostScope.wholeHost(list) ||
                list.scopedWindow == true) return@selectSource
            session?.select(source)
        }
        val prefs = getSharedPreferences("sill", MODE_PRIVATE)
        sv.drawMode = prefs.getBoolean("drawMode", false)
        sv.onDrawModeChange = { on -> prefs.edit().putBoolean("drawMode", on).apply() }
        sv.mirrorScale = PictureScale.of(prefs.getString("mirrorPictureScale", null))
        sv.onMirrorScaleChange = { scale -> prefs.edit().putString("mirrorPictureScale", scale.key).apply() }
        sv.macShortcuts = store.macShortcuts
        sv.onMacShortcutsChange = { on -> store.macShortcuts = on }
        sv.trackpadMode = false
        sv.onTrackpadChange = { on ->
            trackpadExplicit = on
            if (windowList?.scopedWindow != true) store.trackpadMode = on
            sv.refreshFold()
        }
        windowList?.let { applyTrackpadFor(it) }
        sv.onViewportChanged = { publishViewport() }
        sv.frameRateOffer = { currentFrameRateOffer() }
        sv.onFullFrameRate = { rendered, full -> sendFullFrameRate(rendered, full) }
        sv.onScopedFieldTap = { stamp, list, x, y, id ->
            val bound = fieldSession
            canSendViewerInput() && bound != null && stamp == fieldStamp && session === bound &&
                bound.sendScopedFieldTap(list, x, y, id)
        }
        sv.onScopedSlider = { stamp, list, message ->
            val bound = fieldSession
            canSendViewerInput() && bound != null && stamp == fieldStamp && session === bound &&
                bound.sendScopedSlider(list, message)
        }
        sv.onTerminalInput = { stamp, list, events, stillAllowed ->
            val bound = fieldSession
            canSendViewerInput() && bound != null && stamp == fieldStamp && session === bound &&
                bound.sendTerminalInput(list, events, stillAllowed)
        }
        sv.mirrorFieldFocusCurrent = { hint -> session?.scopedFieldFocusForPicture() == hint }
        sv.onScopedFieldInput = { stamp, hint, manual, events, stillAllowed ->
            val bound = fieldSession
            canSendViewerInput() && bound != null && stamp == fieldStamp && session === bound &&
                bound.sendScopedFieldInput(hint, manual, events, stillAllowed)
        }
        sv.onFieldInsert = { stamp, payload, stillAllowed, onUnsent ->
            val bound = fieldSession
            canSendViewerInput() && bound != null && stamp == fieldStamp && session === bound &&
                bound.sendScopedField(payload, stillAllowed, onUnsent)
        }
        sv.onInlineEdit = { stamp, edit, stillAllowed, onUnsent ->
            val bound = fieldSession
            canSendViewerInput() && bound != null && stamp == fieldStamp && session === bound &&
                bound.sendInlineField(edit, stillAllowed, onUnsent)
        }
        sv.onChooseWindow = { onChooseWindow() }
        sv.onMacDockRequest = { requestMacDock(force = false) }
        sv.onMacDockOpen = ::openMacDockApp
        sv.onMirrorGallery = ::showMirrorGallery
        sv.onMirrorWindow = ::focusMirrorWindow
        choiceDialog.onMirrorFocus = ::focusMirrorWindow
        sv.onMirrorDisplay = { requestMirrorChange(display = it) }
        sv.onMirrorControl = { requestMirrorChange(control = it) }
        sv.onMirrorInput = ::sendMirrorInput
        sv.afterMirrorInputWrites = { ready ->
            val bound = session
            if (bound != null) {
                // Run after admitted input and its releases on the same writer. The guard
                // returns false, so this marker produces no packet.
                bound.send(Kind.PING) {
                    main.post { if (session === bound && streamView === sv) ready() }
                    false
                }
            } else ready()
        }
        sv.onMirrorSpace = ::selectMirrorSpace
        sv.onMirrorWorkspace = ::selectMirrorWorkspace
        sv.onMirrorGesture = ::sendMirrorGesture
        sv.onMacGesture = { name, fingers ->
            if (canSendViewerInput() && MacGesture.accepts(windowList?.gestures)) {
                session?.send(Kind.GESTURE, Json.bytes(mapOf("gesture" to name, "fingers" to fingers)))
            }
        }
        sv.onCloseMirrorOverview = ::closeMirrorOverview
        sv.onChooseViewerMode = ::chooseViewerMode
        sv.onUnlockMac = {
            val bound = session
            val live = signInLive()
            if (bound != null) signIn?.start(bound, if (listedSession === bound) windowList else null, live, live)
            syncSignIn()
        }
        signIn = ScreenSignInHost(
            this, main,
            chrome = { on ->
                if (on) {
                    window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    window.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE or WindowManager.LayoutParams.SOFT_INPUT_STATE_HIDDEN)
                } else {
                    window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    window.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_NOTHING or WindowManager.LayoutParams.SOFT_INPUT_STATE_HIDDEN)
                }
            },
            attach = { view -> if (view == null) sv.clearSignIn() else sv.showSignIn(view) },
            changed = { syncSignIn() },
        )
        sv.clearEphemeral()
        clipboard.disconnect()
        clipboard.share = store.shareClipboard
        menus.reset()
        dismissQuitConfirm()
        sv.addSurfaceCallback(object : SurfaceHolder.Callback {
            override fun surfaceCreated(holder: SurfaceHolder) {
                if (streamView === sv) decoder.setSurface(holder.surface)
            }
            override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {}
            override fun surfaceDestroyed(holder: SurfaceHolder) {
                if (streamView === sv) decoder.setSurface(null)
            }
        })
        var lastSize = 0 to 0
        sv.addOnLayoutChangeListener { v, _, _, _, _, _, _, _, _ ->
            val size = v.width to sv.streamWindowHeight
            if (size != lastSize && v.width > 0) {
                lastSize = size
                sv.refreshFold()
                publishViewport()
            }
        }
        val row = MicConsentRow(
            this,
            onConsent = { on -> if (on) armStandaloneMic() else endStandaloneMic() },
            onChooseApp = sv::chooseAppFromSettings,
        )
        micRow = row
        sv.placeAccessory(row)
        streamView = sv
        sv.onPictureQuality = { bitrate -> if (streamView === sv) sendPictureQuality(bitrate) }
        refreshTransferBanner()
        setContentView(sv)
        renderViewerMode()
        syncMacTerminal()
        val bound = session
        if (bound != null && listedSession === bound) {
            windowList?.let { sv.onHostList(it, fieldStamp) }
            bound.scopedFieldFocusForPicture()?.let(sv::onScopedFieldFocus)
        }
        foldWatch?.stop()
        foldWatch = FoldWatch(this) { feature ->
            if (streamView === sv) sv.onWindowFeature(feature)
        }.also { it.start() }
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        window.insetsController?.let {
            it.hide(WindowInsets.Type.systemBars())
            it.systemBarsBehavior = WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        }
        renderMic()
        ensurePickerClock()
    }

    private fun syncMacTerminal() {
        val bound = session
        val offered = bound != null && listedSession === bound && windowList?.viewerModes?.active == ViewerMode.TERMINAL.id &&
            MacTerminal.offered(windowList) && bound.canOpenMacTerminal()
        val pane = macTerminalPane
        if (pane != null && (!offered || pane.session !== bound || !pane.isCurrent())) closeMacTerminal()
    }

    private fun terminalMac(bound: Session) = current?.mac?.let(::savedMac)?.takeIf {
        sessionMac == it.macID && bound.macFingerprint?.contentEquals(it.fingerprint) == true &&
            bound.target.pin?.contentEquals(it.fingerprint) == true
    }

    private fun hideMacTerminalIntent() {
        val bound = session ?: return
        terminalMac(bound)?.let(store::hideTerminalSession)
    }

    private fun restoreMacTerminal() {
        val bound = session ?: return
        val list = windowList ?: return
        if (activeViewerMode != ViewerMode.TERMINAL || pendingViewerMode != null ||
            bound.windowList !== list || list.viewerModes?.active != ViewerMode.TERMINAL.id ||
            !signInForeground || !hasWindowFocus() || chooserOpen || windowChoice.opening ||
            windowChoice.handoffPin != null || signIn?.isOpen == true ||
            streamView?.changingSharedWindow() != false) return
        if (startModeTerminal) {
            if (!bound.canOpenMacTerminal()) return
            startModeTerminal = false
            openMacTerminal()
            return
        }
        openMacTerminal(restoring = true)
    }

    private fun openMacTerminal(restoring: Boolean = false) {
        val bound = session ?: return
        val view = streamView ?: return
        val list = windowList ?: return
        if (activeViewerMode != ViewerMode.TERMINAL || pendingViewerMode != null ||
            bound.windowList !== list || list.viewerModes?.active != ViewerMode.TERMINAL.id ||
            !signInForeground || listedSession !== bound || !MacTerminal.offered(list) ||
            !bound.canOpenMacTerminal() || macTerminalPane != null ||
            getSystemService(KeyguardManager::class.java)?.isKeyguardLocked == true) return
        val mac = terminalMac(bound) ?: return
        val attachment = if (bound.canPersistMacTerminal()) {
            val existing = store.terminalSession(mac, visibleOnly = restoring)
            if (restoring && existing == null) return
            val id = existing ?: UUID.randomUUID()
            if (!restoring && !store.saveTerminalSession(mac, id, visible = true)) {
                tell("Couldn’t save the Terminal session on this device.")
                return
            }
            MacTerminal.Attachment(id, reattach = existing != null)
        } else {
            if (restoring) return
            null
        }
        MacTerminalPane(this, bound, attachment, onExited = { pane ->
            if (macTerminalPane === pane && session === bound && attachment != null) {
                store.clearTerminalSession(mac, attachment.session)
            }
        }, onChangeView = view::showViewerModeOptions) { pane, reason ->
            if (macTerminalPane !== pane || session !== bound) return@MacTerminalPane
            if (reason == MacTerminal.EndReason.MISSING && attachment?.reattach == true) {
                store.clearTerminalSession(mac, attachment.session)
            }
            closeMacTerminal(hide = reason != MacTerminal.EndReason.DISCONNECTED)
            if (!signInForeground) return@MacTerminalPane
            val message = when (reason) {
                null -> null
                MacTerminal.EndReason.EXITED -> "The Terminal session ended."
                MacTerminal.EndReason.UNAVAILABLE -> "Terminal is unavailable on the Mac."
                MacTerminal.EndReason.BUSY -> "Terminal is already in use."
                MacTerminal.EndReason.FAILURE -> "The Terminal session failed."
                MacTerminal.EndReason.LOCKED -> "The Mac was locked."
                MacTerminal.EndReason.DISCONNECTED -> "The Mac connection ended."
                MacTerminal.EndReason.PAUSED -> "The Mac paused Terminal."
                MacTerminal.EndReason.MISSING -> "The saved Terminal session is no longer available."
            }
            if (message != null) tell(message)
            if (reason == null || reason == MacTerminal.EndReason.EXITED) view.showViewerModeOptions()
        }.also {
            sharedKeysRetiredForTerminal.addAll(view.releaseSharedKeysForTerminal())
            macTerminalPane = it
            view.setMacTerminalPane(it)
            it.setInputForeground(true)
            renderViewerMode()
        }
    }

    private fun closeMacTerminal(hide: Boolean = false) {
        if (hide) hideMacTerminalIntent()
        val pane = macTerminalPane ?: return
        macTerminalPane = null
        keysDownInCurrentTerminal.clear()
        pane.retire()
        streamView?.setMacTerminalPane(null)
        renderViewerMode()
    }

    private fun signInLive(): Boolean {
        val bound = session ?: return false
        return signInForeground && sessionLive && !bound.isEnded && listedSession === bound &&
            bound.target.pin != null && !bound.target.plain
    }

    /** The lock flag on the live list is what shows Choose App again. Sign-in never does. */
    private fun syncSignIn() {
        val live = signInLive()
        val list = if (listedSession === session) windowList else null
        streamView?.setUnlockOffer(
            signIn?.offered(list, live, live) != null,
            interactive = signIn?.interactiveOffered(list, live, live) == true,
            handoff = signIn?.handoffOffered(list, live, live) == true,
        )
        val notices = if (live) listOfNotNull(signIn?.notice, signIn?.feedback(list, live, live)) else emptyList()
        streamView?.setSignInNotice(notices.takeIf { it.isNotEmpty() }?.joinToString("\n"))
    }

    private fun releaseSignIn(cause: ScreenSignInLink.Cause) {
        val host = signIn
        signIn = null
        host?.clear(cause)
        window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
        streamView?.setUnlockOffer(false)
        streamView?.setSignInNotice(null)
        streamView?.clearSignIn()
    }

    private fun showConnect() {
        closeMacTerminal()
        main.removeCallbacks(pickerClock)
        closeChooser()
        releaseSignIn(ScreenSignInLink.Cause.DISCONNECT)
        val sv = streamView ?: return
        sv.setRemoteMenusAvailable(false)
        sv.setTransferBanner(null)
        sv.setTileJpegs(emptyMap())
        sv.localPairedDesktop = false
        streamView = null
        foldWatch?.stop()
        foldWatch = null
        menuDialog?.dismiss()
        menuDialog = null
        dismissQuitConfirm()
        pasteV?.let { main.removeCallbacks(it) }
        pasteV = null
        sv.clearEphemeral()
        menus.reset()
        clipboard.disconnect()
        stopMic()
        detachAudio()
        micRow = null
        decoder.shutdown()
        replaceTileStream()
        windowList = null
        cancelMacDockWait()
        dismissMacDockCopies()
        macDock.clear()
        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        window.insetsController?.show(WindowInsets.Type.systemBars())
        (sv.parent as? ViewGroup)?.removeView(sv)
        setContentView(connectRoot)
        renderList()
    }

    /** The Mac's windows, the Desktop, and its apps. Hidden while the host chooses the window. */
    private fun pickWindow() {
        val s = session ?: return
        if (windowList?.scopedWindow == true) {
            AlertDialog.Builder(this).setMessage(HostScope.WAITING).setPositiveButton("OK", null).showSheet()
            return
        }
        val wl = windowList
        val items = ArrayList<Triple<String, String?, () -> Unit>>()
        items.add(Triple("Desktop", null) { s.select(Source.Desktop) })
        wl?.windows?.forEach { w ->
            val label = if (w.title.isBlank()) w.appName else "${w.appName} — ${w.title}"
            items.add(Triple(label, w.bundleID) { s.select(Source.Window(w.id)) })
        }
        items.add(Triple("Open an app…", null) { pickApp() })

        val listView = LinearLayout(this)
        listView.orientation = LinearLayout.VERTICAL
        val scroll = ScrollView(this)
        scroll.addView(listView)
        val dialog = AlertDialog.Builder(this).setTitle(wl?.macName ?: "Windows").setView(scroll).setNegativeButton("Close", null).create()
        for ((i, item) in items.withIndex()) {
            val r = LinearLayout(this)
            r.orientation = LinearLayout.HORIZONTAL
            r.gravity = Gravity.CENTER_VERTICAL
            r.setPadding(dp(20), dp(10), dp(20), dp(10))
            val active = when {
                i == 0 -> wl?.active == Source.Desktop
                i <= (wl?.windows?.size ?: 0) -> wl?.active == Source.Window(wl!!.windows[i - 1].id)
                else -> false
            }
            val img = ImageView(this)
            val bytes = when {
                i in 1..(wl?.windows?.size ?: 0) -> thumbnails[wl!!.windows[i - 1].id]
                else -> null
            } ?: item.second?.let { icons[it] }
            bytes?.let { b -> BitmapFactory.decodeByteArray(b, 0, b.size)?.let { img.setImageBitmap(it) } }
            img.scaleType = ImageView.ScaleType.FIT_CENTER
            r.addView(img, LinearLayout.LayoutParams(dp(72), dp(48)))
            val t = TextView(this)
            t.text = item.first
            (if (active) GalaxyType.HEADLINE else GalaxyType.BODY).style(t)
            t.setPadding(dp(12), 0, 0, 0)
            r.addView(t, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
            r.isClickable = true
            r.setOnClickListener { dialog.dismiss(); item.third() }
            listView.addView(r)
        }
        GalaxyChrome.show(dialog, sheet = true, anchor = window.decorView, workspace = ::dialogWorkspace)
    }

    private fun pickApp() {
        if (windowList?.scopedWindow == true) return
        val s = session ?: return
        val list = apps.sortedBy { it.name.lowercase() }
        if (list.isEmpty()) { AlertDialog.Builder(this).setMessage("The Mac hasn't sent its apps yet.").setPositiveButton("OK", null).showSheet(); return }
        AlertDialog.Builder(this)
            .setTitle("Open an app")
            .setItems(list.map { it.name }.toTypedArray()) { _, i -> s.launchApp(list[i].bundleID) }
            .setNegativeButton("Cancel", null)
            .showSheet()
    }

    // ---------------------------------------------------------------- Clipboard, menus, microphone, fold

    private fun nowSeconds(): Double = System.nanoTime() / 1e9

    /** Drops a field draft when the session object changes, including to none. */
    private fun bindFieldSession(s: Session?) {
        if (fieldSession === s) return
        fieldSession = s
        fieldStamp += 1
        streamView?.onFieldSession(fieldStamp)
    }

    private fun sessionPaired(s: Session?): Boolean =
        s != null && listedSession === s && s.target.pin != null && !s.target.plain

    private fun tilesForeground(): Boolean = inForeground && !stopped

    /** Whole-desktop is the Mac's own mode, and only on a paired session that is not a remote peer. */
    private fun localPairedDesktop(): Boolean {
        val route = current ?: return false
        return activeViewerMode == ViewerMode.MIRROR && sessionPaired(session) &&
            route.nodeId == null && HostScope.wholeHost(windowList)
    }

    private fun replaceTileStream() {
        tileEpoch++
        tileReel.replace()
        thumbnails.clear()
        streamView?.setTileJpegs(emptyMap())
    }

    private fun currentTileJpegs(list: WindowList?): Map<Long, ByteArray> {
        if (activeViewerMode != ViewerMode.MIRROR) return emptyMap()
        if (localPairedDesktop() && tilesForeground() && list != null) {
            return list.windows.take(24).mapNotNull { row -> thumbnails[row.id]?.let { row.id to it } }.toMap()
        }
        return tileReel.sync(list, sessionPaired(session), tilesForeground())
    }

    private fun syncTiles(list: WindowList?) {
        streamView?.localPairedDesktop = localPairedDesktop()
        streamView?.setTileJpegs(currentTileJpegs(list))
    }

    /** Drops the old picture, mic, and menus. The Surface and the stream view stay up. */
    private fun clearLiveHandles() {
        stopMic()
        detachAudio()
        menus.reset()
        dismissQuitConfirm()
        clipboard.disconnect()
        replaceTileStream()
        decoder.reset()
    }

    private fun beginSwitch(pin: WindowChoice.Pin, untilMs: Long) {
        if (userEnded || windowChoice.handoffPin?.macID != pin.macID) return
        val mac = current?.mac
        val saved = mac?.let { paired ->
            store.pairedMacs().firstOrNull { it.macID == paired.macID && it.fingerprint.contentEquals(paired.fingerprint) }
        }
        if (mac == null || mac.macID != pin.macID || saved == null) {
            abortSwitch("Couldn't stay with this Mac.")
            return
        }
        closeChooser()
        cancelReconnect()
        streamView?.showSwitching(true)
        refreshPickerOffer()
        ensurePickerClock()
        val run = switchRetry ?: Runnable { attemptSwitch(pin, untilMs) }.also { switchRetry = it }
        main.removeCallbacks(run)
        if (SystemClock.uptimeMillis() >= untilMs) {
            abortSwitch("The window switch expired.")
            return
        }
        main.postDelayed(run, 1_000L)
    }

    private fun attemptSwitch(pin: WindowChoice.Pin, untilMs: Long) {
        val now = SystemClock.uptimeMillis()
        if (userEnded) return
        if (windowChoice.handoffPin?.macID != pin.macID || now >= untilMs) {
            windowChoice.handoffExpired(now.coerceAtLeast(untilMs))
            finishSwitchOverlay()
            return
        }
        val c = current
        val mac = c?.mac
        val saved = mac?.let { paired ->
            store.pairedMacs().firstOrNull { it.macID == paired.macID && it.fingerprint.contentEquals(paired.fingerprint) }
        }
        if (c == null || mac == null || mac.macID != pin.macID || saved == null) {
            abortSwitch("Couldn't stay with this Mac.")
            return
        }
        if (session != null || busy || connectPending) {
            main.postDelayed(switchRetry ?: return, 1_000L)
            return
        }
        val listed = if (c.nodeId == null) found.firstOrNull { matchPaired(it, listOf(saved)) != null } else null
        val next = when {
            c.nodeId != null -> c.copy(mac = saved)
            listed != null -> c.copy(target = Target(listed.host, listed.port, saved.fingerprint), mac = saved)
            else -> c.copy(mac = saved)
        }
        current = next
        startSession(next, retry = true)
        if (!userEnded && windowChoice.handoffPin != null && session == null && !connectPending && !busy) {
            main.postDelayed(switchRetry ?: return, 1_000L)
        }
    }

    private fun continueSwitch() {
        val pin = windowChoice.handoffPin ?: return
        beginSwitch(pin, windowChoice.switchingUntil)
    }

    private fun finishSwitchOverlay() {
        switchRetry?.let { main.removeCallbacks(it) }
        switchRetry = null
        streamView?.showSwitching(false)
        refreshPickerOffer()
        if (session == null && !connectPending && !userEnded) showConnect()
    }

    private fun abortSwitch(status: String?) {
        windowChoice.cancel()
        switchRetry?.let { main.removeCallbacks(it) }
        switchRetry = null
        closeChooser()
        streamView?.showSwitching(false)
        if (session == null) showConnect()
        refreshPickerOffer()
        if (status != null) setStatus(status)
    }

    /** A deliberate connect replaces a window handoff. A retry must not call this. */
    private fun abandonHandoffForUserStart() {
        if (windowChoice.handoffPin == null) return
        windowChoice.cancel()
        switchRetry?.let { main.removeCallbacks(it) }
        switchRetry = null
        streamView?.showSwitching(false)
        closeChooser()
    }

    private fun stopWindowSwitch() {
        windowChoice.cancel()
        switchRetry?.let { main.removeCallbacks(it) }
        switchRetry = null
        main.removeCallbacks(pickerClock)
        closeChooser()
        streamView?.showSwitching(false)
    }

    private fun ensurePickerClock() {
        main.removeCallbacks(pickerClock)
        main.postDelayed(pickerClock, 500)
    }

    private fun onPickerClock() {
        if (streamView == null) return
        val now = SystemClock.uptimeMillis()
        windowChoice.expireSearch(now)
        if (chooserOpen && windowChoice.phase(now) == null) closeChooser()
        if (windowChoice.grantExpired(now) && !inlinePickerWanted()) chooserOpen = true
        queuedPickerRefresh?.let { queued ->
            val phase = windowChoice.phase(now)
            val listening = (chooserOpen || inlinePickerWanted()) && !pickerPaused
            when {
                !listening || !inForeground || session !== queued.owner || windowList?.launchID != queued.launchID ||
                    windowList?.locked == true -> queuedPickerRefresh = null
                queued.readyOffer != null -> {
                    if (phase == WindowPicker.Phase.READY && !wantedInstalled() && windowChoice.offer(now) == queued.readyOffer) {
                        onChoiceRequest(showPreviews = true, refreshReadyPreviews = true)
                    } else {
                        queuedPickerRefresh = null
                    }
                }
                phase == WindowPicker.Phase.AVAILABLE -> onChoiceRequest(showPreviews = queued.showPreviews)
                phase != WindowPicker.Phase.DENIED -> queuedPickerRefresh = null
            }
        }
        syncPickerChrome()
        syncPickerSurface(now)
        maybeRequestCatalog(now)
        if (windowChoice.handoffExpired(now)) finishSwitchOverlay()
        if (streamView != null) main.postDelayed(pickerClock, 500)
    }

    private fun refreshPickerOffer() {
        streamView?.windowPickerOffered = activeViewerMode == ViewerMode.WINDOWS && windowChoice.offered
    }

    /** Opening, a phone-local refusal, or the Choose App button. Does not send. */
    private fun syncPickerChrome() {
        val view = streamView ?: return
        val opening = windowChoice.opening
        view.showOpening(opening)
        view.pickerNotice = if (opening || windowChoice.handoffPin != null) null
            else windowChoice.denialNote ?: windowChoice.localNote
        refreshPickerOffer()
    }

    private fun onChooseWindow() {
        if (activeViewerMode != ViewerMode.WINDOWS || pendingViewerMode != null) return
        if (session == null || streamView == null || windowChoice.handoffPin != null) return
        val now = SystemClock.uptimeMillis()
        if (windowChoice.phase(now) == null) return
        windowChoice.acknowledgeNotice()
        syncPickerChrome()
        if (inlinePickerWanted()) {
            chooserOpen = false
            syncPickerSurface(now)
            maybeRequestCatalog(now)
            return
        }
        chooserOpen = true
        if (windowChoice.phase(now) == WindowPicker.Phase.AVAILABLE) onChoiceRequest()
        else refreshChooser(now)
    }

    private fun showMirrorGallery() {
        if (!inForeground || stopped || pickerPaused || !mirrorGalleryAllowed()) return
        val now = SystemClock.uptimeMillis()
        if (windowChoice.phase(now) == null) return
        windowChoice.acknowledgeNotice()
        chooserOpen = true
        if (windowChoice.phase(now) == WindowPicker.Phase.AVAILABLE) onChoiceRequest(showPreviews = true)
        else refreshChooser(now)
    }

    /** Running on a new session. The All Apps tab stays for the rest of that session. */
    private fun rememberCatalogSession() {
        val live = session
        if (live === catalogSession) return
        catalogSession = live
        catalogInstalled = false
    }

    /**
     * The inline list replaces Choose App only on a capable, unlocked, waiting Mac.
     * An active share, a lock, and an older host keep the dialog or the button.
     */
    private fun inlinePickerWanted(): Boolean {
        if (activeViewerMode != ViewerMode.WINDOWS || pendingViewerMode != null) return false
        if (!inForeground || stopped || pickerPaused) return false
        if (session == null || streamView == null || listedSession !== session) return false
        if (!windowChoice.supportsAllApps || windowChoice.handoffPin != null || windowChoice.opening) return false
        val list = windowList ?: return false
        return list.scopedWindow == true && list.active == Source.None && list.locked != true
    }

    private fun wantedInstalled(): Boolean = activeViewerMode == ViewerMode.WINDOWS &&
        catalogInstalled && windowChoice.supportsAllApps

    private fun syncPickerSurface(now: Long) {
        rememberCatalogSession()
        val inline = inlinePickerWanted()
        if (!inline && !chooserOpen) stopPickerPreviews()
        streamView?.setInlinePicker(inline)
        if (inline && chooserOpen) {
            chooserOpen = false
            choiceDialog.dismiss()
        }
        if (!inline) choiceDialog.clearInline()
        when {
            inline -> renderChooser(now, inline = true)
            chooserOpen -> refreshChooser(now)
        }
    }

    private fun refreshChooser(now: Long) {
        if (!chooserOpen) {
            closeChooser()
            return
        }
        renderChooser(now, inline = false)
    }

    private fun syncPickerPreviews(now: Long): PickerPreviews.Catalog? {
        val request = pickerPreviewRequest ?: return null
        val owner = request.owner
        if (owner !== session || owner.isEnded || !sessionPaired(owner) || !inForeground || stopped || pickerPaused ||
            (!chooserOpen && !inlinePickerWanted()) || wantedInstalled() ||
            !WindowPicker.canSend(windowList, mirrorGallery = mirrorGalleryAllowed()) ||
            windowList?.windowPicker?.supportsPreviews != true) {
            stopPickerPreviews()
            return null
        }
        val offer = windowChoice.offer(now)
        if (offer == null) {
            if (pickerPreviews != null || windowChoice.phase(now) != WindowPicker.Phase.PENDING) stopPickerPreviews()
            return null
        }
        val previous = pickerPreviews
        if ((previous != null && previous.offer != offer) || windowChoice.showsInstalled(now)) {
            stopPickerPreviews()
            return null
        }
        val catalog = previous ?: PickerPreviews.Catalog(offer, request.windowPreviews, request.offscreenPreviews)
            .also { pickerPreviews = it }
        catalog.observePage(
            windowChoice.page(now), windowChoice.pageCount(now), windowChoice.echoedQuery(now), windowChoice.choices(now),
        )
        return catalog
    }

    private fun stopPickerPreviews(notifyHost: Boolean = true) {
        val owner = pickerPreviewRequest?.owner ?: return
        pickerPreviewRequest = null
        pickerPreviews = null
        choiceDialog.clearPreviews()
        if (notifyHost && owner === session && sessionPaired(owner)) {
            owner.sendWindowPicker(WindowPicker.cancelPreviewsBody())
        }
    }

    private fun renderChooser(now: Long, inline: Boolean) {
        val gallery = mirrorGalleryAllowed()
        if (!gallery && activeViewerMode != ViewerMode.WINDOWS) {
            closeChooser()
            return
        }
        val previewCatalog = syncPickerPreviews(now)
        val phase = windowChoice.phase(now)
        if (phase == null || session == null || streamView == null) {
            if (inline) choiceDialog.clearInline() else closeChooser()
            return
        }
        val wanted = wantedInstalled()
        val listed = windowChoice.showsInstalled(now)
        val mismatch = wanted != listed &&
            (phase == WindowPicker.Phase.READY || phase == WindowPicker.Phase.PENDING)
        val note = windowChoice.denialNote ?: windowChoice.localNote
        val shown = when {
            queuedPickerRefresh?.readyOffer != null ||
                (queuedPickerRefresh != null && phase == WindowPicker.Phase.DENIED) -> WindowPicker.Phase.PENDING
            mismatch || (inline && phase == WindowPicker.Phase.AVAILABLE && note == null) -> WindowPicker.Phase.PENDING
            else -> phase
        }
        val choices = if (!mismatch && shown == WindowPicker.Phase.READY) windowChoice.choices(now) else emptyList()
        val previewCards = previewCatalog?.cardsFor(choices)
        val previewOwner = session
        val previewOffer = windowChoice.offer(now)
        val previewAvailable = previewOwner != null && previewAskAllowed(previewOwner, wanted)
        val statusNote = if (shown == WindowPicker.Phase.PENDING) {
            if (pickerPreviewRequest != null || queuedPickerRefresh?.showPreviews == true) "Loading apps and previews…" else null
        } else note
        val canSuggest = !gallery && !wanted && session?.target?.pin != null && session?.target?.plain == false &&
            listedSession === session && RecentSharedApp.canSuggest(windowList)
        val recent = if (canSuggest) sessionMac?.let(store::lastSharedApp) else null
        val reopen = windowChoice.supportsReopenLast && canSuggest
        val favoriteSession = session
        val favoriteMac = sessionMac?.takeIf {
            !gallery &&
            favoriteSession?.target?.pin != null && favoriteSession.target.plain == false &&
                listedSession === favoriteSession && windowList?.scopedWindow == true && windowList?.locked != true
        }
        choiceDialog.setFavorites(favoriteMac?.let(store::favoriteApps).orEmpty(), enabled = favoriteMac != null) { bundleID, capturedOffer ->
            val current = SystemClock.uptimeMillis()
            if (favoriteMac != null && session === favoriteSession && listedSession === favoriteSession &&
                inForeground && !stopped && windowList?.locked != true && sessionMac == favoriteMac &&
                capturedOffer == windowChoice.offer(current) &&
                windowChoice.choices(current).any { it.bundleID == bundleID }) {
                store.toggleFavoriteApp(favoriteMac, bundleID)
                refreshOpenChooser(current)
            }
        }

        val onChoose = { id: String, offer: String -> onChoicePicked(id, offer) }
        val onRequest = { onChoiceRequest(showPreviews = true) }
        val onPreview = {
            if (previewOwner != null && session === previewOwner && previewOffer != null &&
                windowChoice.offer(SystemClock.uptimeMillis()) == previewOffer && (inlinePickerWanted() || chooserOpen)) {
                onChoiceRequest(showPreviews = true, refreshReadyPreviews = true)
            }
        }
        val onPage = { page: Int, offer: String -> onChoicePage(page, offer) }
        val onCatalog = { installed: Boolean ->
            if (installed != catalogInstalled) {
                catalogInstalled = installed
                queuedPickerRefresh = null
                onChoiceRequest(installed)
            }
        }
        val onQuery = { query: String -> onChoiceQuery(query) }
        val search = windowChoice.supportsSearch
        val query = windowChoice.echoedQuery(now)
        val searching = windowChoice.searchOutstanding()
        val searchFailure = windowChoice.searchFailure
        if (inline) {
            val host = streamView?.inlinePickerHost ?: return
            choiceDialog.showInline(
                host, shown, choices, windowChoice.page(now), windowChoice.pageCount(now),
                windowChoice.requestedPage, previewOffer, statusNote,
                onChoose, onRequest, onPage, recent, reopen, wanted, windowChoice.supportsAllApps, onCatalog,
                search, query, searching, searchFailure, onQuery, previewCards, previewAvailable, onPreview,
            )
        } else {
            choiceDialog.show(
                shown, choices, windowChoice.page(now), windowChoice.pageCount(now),
                windowChoice.requestedPage, previewOffer, statusNote,
                onChoose, onRequest, onPage, { dismissPickerInput() },
                recent, reopen, wanted, windowChoice.supportsAllApps && !gallery, onCatalog,
                search, query, searching, searchFailure, onQuery, previewCards, previewAvailable, onPreview,
                galleryOnly = gallery,
            )
        }
    }

    private fun onChoiceRequest(
        installed: Boolean = wantedInstalled(),
        showPreviews: Boolean = chooserOpen,
        refreshReadyPreviews: Boolean = false,
    ) {
        val now = SystemClock.uptimeMillis()
        val bound = session ?: return
        if (!inForeground || stopped || pickerPaused || windowChoice.handoffPin != null) return
        val phase = windowChoice.phase(now) ?: return
        val inline = inlinePickerWanted()
        val previews = showPreviews && previewAskAllowed(bound, installed)
        if (refreshReadyPreviews && !previews) {
            queuedPickerRefresh = null
            refreshOpenChooser(now)
            return
        }
        if (phase == WindowPicker.Phase.DENIED && (chooserOpen || inline)) {
            queuedPickerRefresh = QueuedPickerRefresh(bound, windowList?.launchID, previews)
            refreshOpenChooser(now)
            return
        }
        if (phase != WindowPicker.Phase.AVAILABLE && phase != WindowPicker.Phase.READY) return
        val body = windowChoice.request(now, installed && windowChoice.supportsAllApps, previews, refreshReadyPreviews) ?: run {
            // A tap can land during catalog spacing or a page turn. Retry only for this same offer.
            val offer = windowChoice.offer(now)
            if (refreshReadyPreviews && offer != null) {
                queuedPickerRefresh = QueuedPickerRefresh(bound, windowList?.launchID, previews, offer)
            }
            refreshOpenChooser(now)
            return
        }
        queuedPickerRefresh = null
        stopPickerPreviews()
        if (!bound.sendWindowPicker(body)) windowChoice.abandonRequest()
        else if (previews) {
            pickerPreviewRequest = PickerPreviewRequest(bound, windowChoice.supportsWindowPreviews,
                windowChoice.supportsOffscreenPreviews)
        }
        refreshPickerOffer()
        if (inline) {
            chooserOpen = false
            renderChooser(SystemClock.uptimeMillis(), inline = true)
        } else {
            chooserOpen = true
            refreshChooser(SystemClock.uptimeMillis())
        }
    }

    /** Running-catalog previews on a host that advertised them. Installed apps never opt in. */
    private fun previewAskAllowed(bound: Session, installed: Boolean): Boolean =
        mirrorGalleryAllowed() && !installed && sessionPaired(bound) && windowChoice.supportsPreviews &&
            windowList?.windowPicker?.supportsPreviews == true

    private fun refreshOpenChooser(now: Long) {
        if (inlinePickerWanted()) renderChooser(now, inline = true)
        else if (chooserOpen) refreshChooser(now)
    }

    /** Asks again when the list is missing or still shows the other catalog. A denial waits for Refresh List. */
    private fun maybeRequestCatalog(now: Long) {
        if (!inForeground || stopped || pickerPaused || windowChoice.handoffPin != null || windowChoice.opening) return
        val inline = inlinePickerWanted()
        val phase = windowChoice.phase(now) ?: return
        if (phase == WindowPicker.Phase.PENDING || phase == WindowPicker.Phase.DENIED) return
        if (!inline && !chooserOpen) return
        if (inline && (windowChoice.localNote != null || windowChoice.denialNote != null)) return
        val wanted = wantedInstalled()
        val mismatch = phase == WindowPicker.Phase.READY && windowChoice.showsInstalled(now) != wanted
        if (phase == WindowPicker.Phase.AVAILABLE || mismatch) onChoiceRequest(wanted)
    }

    private fun onChoiceQuery(query: String) {
        val now = SystemClock.uptimeMillis()
        val bound = session ?: return
        if (windowChoice.handoffPin != null) return
        val body = windowChoice.requestQuery(query, now) ?: run {
            refreshOpenChooser(now)
            return
        }
        if (!bound.sendWindowPicker(body)) windowChoice.failUnsentQuery()
        refreshOpenChooser(SystemClock.uptimeMillis())
    }

    private fun onChoicePage(page: Int, offer: String) {
        val now = SystemClock.uptimeMillis()
        val bound = session ?: return
        if (windowChoice.handoffPin != null) return
        if (windowChoice.offer(now) != offer) {
            refreshOpenChooser(now)
            return
        }
        val body = windowChoice.requestPage(page, offer, now) ?: return
        if (!bound.sendWindowPicker(body)) windowChoice.abandonPage()
        refreshOpenChooser(SystemClock.uptimeMillis())
    }

    private fun onChoicePicked(id: String, offer: String) {
        if (activeViewerMode != ViewerMode.WINDOWS) return
        val now = SystemClock.uptimeMillis()
        val bound = session ?: return
        if (windowChoice.handoffPin != null) return
        if (windowChoice.offer(now) != offer) {
            refreshOpenChooser(now)
            return
        }
        if (windowChoice.phase(now) != WindowPicker.Phase.READY) return
        if (windowChoice.choices(now).none { it.id == id }) return
        val body = windowChoice.choose(id, now) ?: return
        stopPickerPreviews()
        if (!bound.sendWindowPicker(body)) {
            windowChoice.releaseUnsent()
            if (inlinePickerWanted()) renderChooser(SystemClock.uptimeMillis(), inline = true)
            else {
                chooserOpen = true
                refreshChooser(SystemClock.uptimeMillis())
            }
            syncPickerChrome()
            return
        }
        chooserOpen = false
        choiceDialog.dismiss()
        syncPickerChrome()
        syncPickerSurface(SystemClock.uptimeMillis())
    }

    private fun closeChooser() {
        stopPickerPreviews()
        queuedPickerRefresh = null
        chooserOpen = false
        choiceDialog.dismiss()
    }

    /** Cancel or a covered activity. A choose already on the socket stays until the Mac answers it. */
    private fun dismissPickerInput() {
        val now = SystemClock.uptimeMillis()
        stopPickerPreviews()
        windowChoice.clearOutstandingInput()
        queuedPickerRefresh = null
        chooserOpen = false
        choiceDialog.dismiss()
        syncPickerSurface(now)
    }

    private fun pausePicker() {
        stopPickerPreviews()
        pickerPaused = true
        if (chooserOpen || streamView?.inlinePickerVisible == true || windowChoice.opening) {
            windowChoice.clearOutstandingInput()
        }
        queuedPickerRefresh = null
        chooserOpen = false
        choiceDialog.dismiss()
        streamView?.setInlinePicker(false)
    }

    private fun onList(list: WindowList) {
        val now = SystemClock.uptimeMillis()
        val macId = current?.mac?.macID
        val hadLocalFailure = windowChoice.localNote != null
        syncViewerMode(list)
        windowChoice.observe(list, now, current?.mac != null, macId, mirrorGallery = mirrorGalleryAllowed(list))
        rememberCatalogSession()
        streamView?.setInlinePicker(inlinePickerWanted())
        val arrival = windowChoice.noteStream(list, macId, now)
        if (macDock.observe(list)) {
            dismissMacDockCopies()
            cancelMacDockWait()
            requestMacDock(force = true)
        }
        if (!MacDock.advertised(list) || list.locked == true) dismissMacDockCopies()
        macDock.opening?.takeIf { it.windows && list.active is Source.Window && list.active != macDockOpenedFrom }?.let {
            macDock.abandon(it)
            cancelMacDockWait()
            streamView?.showSwitching(false)
        }
        streamView?.setMacDock(macDock.catalog, macDock.icons)
        streamView?.onHostList(list, fieldStamp)
        val live = signInLive()
        signIn?.onList(list, live, live)
        syncSignIn()
        if (list.locked == true) {
            galaxyUpdate.onLocked()
            fileTransfer.onMacLocked()
        }
        applyTrackpadFor(list)
        streamView?.refreshFold()
        syncPickerChrome()
        if (arrival != WindowChoice.Arrival.IGNORED) {
            switchRetry?.let { main.removeCallbacks(it) }
            switchRetry = null
            streamView?.showSwitching(false)
        }
        val waitingForHold = inForeground && SystemClock.elapsedRealtime() < resumeGraceUntil &&
            list.scopedWindow == true && list.active == Source.None && list.locked != true
        if (waitingForHold) {
            streamView?.showSwitching(true)
            resumeOverlayClear?.let { main.removeCallbacks(it) }
            val clear = Runnable {
                resumeOverlayClear = null
                if (windowChoice.handoffPin == null) {
                    streamView?.showSwitching(false)
                    restoreMacTerminal()
                }
            }
            resumeOverlayClear = clear
            main.postDelayed(clear, 2_000L)
        } else if (list.active != Source.None) {
            resumeGraceUntil = 0L
            resumeOverlayClear?.let { main.removeCallbacks(it) }
            resumeOverlayClear = null
            if (windowChoice.handoffPin == null) streamView?.showSwitching(false)
        }
        when {
            arrival == WindowChoice.Arrival.CONFIRMED || arrival == WindowChoice.Arrival.FOREIGN -> closeChooser()
            !windowChoice.offered -> closeChooser()
            arrival == WindowChoice.Arrival.EXPIRED && !inlinePickerWanted() &&
                (windowChoice.phase(now) == WindowPicker.Phase.DENIED || (!hadLocalFailure && windowChoice.localNote != null)) ->
                chooserOpen = true
        }
        syncPickerSurface(now)
        maybeRequestCatalog(now)
        syncViewerClipboard()
        menus.subscribe()?.let { session?.sendJson(Kind.FETCH_MENU, it) }
        mic?.onWindowList(list)
        renderMic()
    }

    /**
     * A shared window starts on direct touch even when Trackpad was saved by an older build.
     * Show Trackpad during this session is [trackpadExplicit] and is the only way the pad appears.
     * A whole-host session still starts from the saved choice.
     */
    private fun applyTrackpadFor(list: WindowList) {
        val sv = streamView ?: return
        val on = ScopedFit.trackpadEnabled(store.trackpadMode, list.scopedWindow == true, trackpadExplicit)
        sv.applyTrackpadMode(on)
    }

    private fun refreshTransferBanner() {
        streamView?.setTransferBanner(fileTransfer.card ?: galaxyUpdate.progressBanner ?: dockNotice)
    }

    /** A C14 chip docked where the transfer card goes, above the keyboard and the inset; it leaves after 4 s. */
    private var dockNotice: View? = null
    private val dockNoticeExpiry = Runnable {
        dockNotice = null
        refreshTransferBanner()
    }

    /** Show [label] as a docked chip with [glyph], or as [tell] when no stream view can dock it. */
    private fun showDockNotice(glyph: ViewerGlyph, label: String) {
        main.removeCallbacks(dockNoticeExpiry)
        if (streamView == null) {
            dockNotice = null
            tell(label)
            return
        }
        val icon = ViewerIcon(glyph, dp(DesignTokens.Component.Icon.MD_DP), DesignTokens.Fg.SECONDARY)
        dockNotice = GalaxyStyles.chip(this, icon, label).apply {
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
        }
        refreshTransferBanner()
        main.postDelayed(dockNoticeExpiry, GalaxyStyles.TOAST_MS)
    }

    private fun pickerDialogWorkspace(): android.graphics.Rect? {
        val view = streamView ?: return null
        val pane = view.pickerDialogPane() ?: return null
        val origin = IntArray(2)
        view.getLocationOnScreen(origin)
        return android.graphics.Rect(pane.left, pane.top, pane.right, pane.bottom).apply {
            offset(origin[0], origin[1])
        }
    }

    private fun dialogWorkspace(): android.graphics.Rect? {
        val view = streamView ?: return if (::connectRoot.isInitialized) connectRoot.dialogWorkspace() else null
        if (view.width <= 0 || view.streamWindowHeight <= 0) return null
        val hinge = FoldWatch.hingeIn(view, view.windowFeature) ?: return null
        val layout = FoldPosture.layout(view.width, view.streamWindowHeight, hinge, directTouch = false)
        val other = layout.controls ?: return null
        val safeBottom = view.height
        val pane = listOf(layout.picture, other).maxBy {
            it.width.toLong() * (minOf(it.bottom, safeBottom) - it.top).coerceAtLeast(0)
        }
        if (pane.top >= safeBottom) return null
        val origin = IntArray(2)
        view.getLocationOnScreen(origin)
        return android.graphics.Rect(pane.left, pane.top, pane.right, minOf(pane.bottom, safeBottom)).apply {
            offset(origin[0], origin[1])
        }
    }

    private fun attachMic(s: Session) {
        stopMic()
        mic = MicUplink(this, send = { payload, timestamp, current ->
            if (session === s) s.sendAt(Kind.MICROPHONE, payload, timestamp) {
                val ending = payload.size == 1 && payload[0].toInt() == MicMessage.TYPE_END
                current() && session === s && MicScopes.sendAllowed(micScope, s, s.windowList, ending)
            }
        }, onPermissionLost = {
            revokeMicConsent()
        }, onStateChanged = {
            renderMic()
        })
        mic?.setPermissionGranted(checkSelfPermission(MicUplink.PERMISSION) == PackageManager.PERMISSION_GRANTED)
        mic?.setInForeground(audioForeground)
    }

    private fun stopMic() {
        micPermission = null
        val current = synchronized(voiceMicGate) {
            mic?.setConsent(false)
            micScope = null
            mic.also { mic = null }
        } ?: return
        current.close()
    }

    private fun attachAudio(bound: Session) {
        detachAudio()
        val name = audioDecoderName ?: return
        if (bound.target.pin == null || bound.target.plain) return
        audio = ScopedAudioOutput(this, bound, name, changed = { main.post { renderAudio() } },
            voiceEnded = ::onVoiceEnded).also {
            it.setForeground(audioForeground)
        }
    }

    private fun detachAudio() {
        val output = audio
        audio = null
        if (output != null && micPermission?.output === output) micPermission = null
        output?.close()
    }

    private fun renderAudio() {
        val output = audio
        val voiceId = output?.voiceId()
        val voice = voiceId != null && micScope?.let { it.combined && it.nonce == voiceId } == true
        streamView?.setAppAudio(VoiceUi(output?.currentGrant(), output?.isListening() == true, voice,
            voice && output.isMuted()))
    }

    private fun enableAudio(output: ScopedAudioOutput, grant: String, voice: Long? = null): Boolean {
        if (audio !== output || session !== output.session || !audioForeground || output.currentGrant() != grant) return false
        if (output.enable(grant, voice)) return true
        tell(when {
            voice != null -> "Voice chat is unavailable while a call or another app is using audio."
            isViewerMirror(windowList) -> getString(R.string.viewer_mirror_audio_unavailable)
            else -> "App audio is unavailable right now."
        })
        return false
    }

    /** Hear/Mute. During voice chat this only mutes the speaker side; the microphone keeps going. */
    private fun setAppAudio(grant: String, enable: Boolean) {
        val output = audio ?: return
        val scope = micScope
        if (scope?.combined == true && output.voiceId() == scope.nonce) {
            output.setMuted(grant, !enable)
        } else if (enable) {
            enableAudio(output, grant)
        } else {
            output.stop(grant)
        }
        renderAudio()
    }

    private fun startVoiceChat(grant: String) {
        val output = audio ?: return
        val bound = output.session
        val uplink = mic ?: return
        if (session !== bound || output.currentGrant() != grant || !audioForeground) return
        val scope = MicScope.arm(bound, bound.windowList, grant, ++micNonce) ?: run {
            tell("Voice chat needs the Mac to share this window's microphone and sound.")
            return
        }
        requestMicPermission(bound, uplink, scope, output)
    }

    private fun requestMicPermission(bound: Session, uplink: MicUplink, scope: MicScope?, output: ScopedAudioOutput?) {
        if (micPermission != null || micPermissionInFlight || permissionGuideRequest != null) return
        val action = ViewerPermission.MICROPHONE.action(this)
        if (action == PermissionAction.SETTINGS) {
            showPermissionGuide(listOf(ViewerPermission.MICROPHONE))
            return
        }
        val granted = action == PermissionAction.ALLOWED
        micPermission = MicPermission(bound, uplink, scope, output, granted)
        if (granted) {
            finishMicPermission()
        } else {
            micPermissionInFlight = true
            requestPermissions(arrayOf(MicUplink.PERMISSION), MicUplink.PERMISSION_REQUEST)
        }
        renderMic()
    }

    /** Permission only arms the same uplink and window that the user chose. */
    private fun finishMicPermission() {
        val pending = micPermission ?: return
        if (!pending.approved || !audioForeground) return
        try {
            armMicAfterPermission(pending)
        } finally {
            micPermission = null
        }
    }

    private fun armMicAfterPermission(pending: MicPermission) {
        val bound = pending.bound
        val scope = pending.scope
        val output = pending.output
        val grant = scope?.audioGrant
        fun sameGrant(): Boolean = session === bound && mic === pending.uplink && pending.matches(bound.windowList)
        if (!sameGrant() || checkSelfPermission(MicUplink.PERMISSION) != PackageManager.PERMISSION_GRANTED) return
        if (output != null && scope != null && grant != null && !enableAudio(output, grant, voice = scope.nonce)) return
        val armed = synchronized(voiceMicGate) {
            if (!sameGrant()) false else {
                // End any existing consent before arming the new scope.
                pending.uplink.setConsent(false)
                micScope = scope
                pending.uplink.setPermissionGranted(true)
                pending.uplink.setConsent(true)
                true
            }
        }
        if (!armed && grant != null) output?.stop(grant)
        renderMic()
        renderAudio()
    }

    /** Explicit Stop Voice Chat: both directions end; starting again needs fresh consent. */
    private fun stopVoiceChat() {
        if (micPermission?.output != null) micPermission = null
        val ended = synchronized(voiceMicGate) {
            val scope = micScope?.takeIf { it.combined }
            if (scope != null) {
                mic?.setConsent(false)
                micScope = null
            }
            scope
        }
        audio?.let { output ->
            if (output.voiceId() != null) output.currentGrant()?.let(output::stop)
            ended?.audioGrant?.let(output::stop)
        }
        renderMic()
        renderAudio()
    }

    /** Main thread. The voice-mode playback ended (focus, noisy, screen off, route, mode, grant, stop). */
    private fun onVoiceEnded(id: Long) {
        val ended = synchronized(voiceMicGate) {
            val scope = micScope
            if (scope?.combined == true && scope.nonce == id) {
                mic?.setConsent(false)
                micScope = null
                true
            } else false
        }
        if (ended) renderMic()
        renderAudio()
    }

    private fun armStandaloneMic() {
        val bound = session
        val uplink = mic
        if (bound == null || uplink == null || !audioForeground || listedSession !== bound) return renderMic()
        val list = windowList
        val scope = when {
            MicScopes.unscoped(list) -> null
            else -> MicScope.arm(bound, list, null, ++micNonce) ?: return renderMic()
        }
        val live = bound.windowList
        if (!(scope?.matches(bound, live) ?: MicScopes.unscoped(live))) return renderMic()
        requestMicPermission(bound, uplink, scope, output = null)
    }

    private fun endStandaloneMic() {
        if (micPermission?.output == null) micPermission = null
        if (micScope?.combined == true) return stopVoiceChat()
        synchronized(voiceMicGate) {
            mic?.setConsent(false)
            micScope = null
        }
        renderMic()
    }

    /** Background, lock and a refused permission: every consent ends, voice chat included. */
    private fun revokeMicConsent() {
        val ended = synchronized(voiceMicGate) {
            mic?.setConsent(false)
            micScope.also { micScope = null }
        }
        if (ended?.combined == true) ended.audioGrant?.let { grant -> audio?.stop(grant) }
        renderMic()
        renderAudio()
    }

    /** Any thread. Ends a scoped consent whose session, launch, window or grants no longer hold. */
    private fun revokeMicScope(bound: Session, list: WindowList?) {
        val ended = synchronized(voiceMicGate) {
            micPermission?.let { pending ->
                if (pending.bound === bound && !pending.matches(list)) pending.revoked = true
            }
            val scope = micScope ?: return
            if (session !== bound || scope.owner !== bound || scope.matches(bound, list)) return
            mic?.setConsent(false)
            micScope = null
            scope
        }
        main.post {
            if (ended.combined) ended.audioGrant?.let { grant -> audio?.takeIf { it.session === bound }?.stop(grant) }
            renderMic()
            renderAudio()
        }
    }

    private fun renderMic() {
        val row = micRow ?: return
        val uplink = mic ?: return
        val panel = uplink.panel()
        val list = windowList
        val grant = MicScopes.micGrant(list)
        val chooseAgain = grant == null && list?.scopedMicSetup == ScopedMicrophoneSetup.RESELECT && windowChoice.offered
        val shown = when {
            list?.scopedWindow == true && grant == null -> {
                val detail = when (list.scopedMicSetup) {
                    ScopedMicrophoneSetup.OFF -> "The Mac isn’t taking a microphone. On the Mac, open AppShare Settings → Audio and check AppShare Microphone."
                    ScopedMicrophoneSetup.DRIVER_UNAVAILABLE -> "On the Mac, open AppShare Settings → Audio to check the AppShare Microphone driver."
                    ScopedMicrophoneSetup.RESELECT -> if (chooseAgain) "The Mac microphone driver is ready. Choose this window again to use it."
                        else "On the Mac, reopen Share Window and enable the device microphone."
                    null -> "On the Mac, open AppShare Settings → Audio and check AppShare Microphone, then share this window again with its microphone enabled."
                }
                panel.copy(title = "Device microphone", detail = detail,
                    consent = false, enabled = false)
            }
            list?.scopedWindow == true -> {
                val app = list.windows.firstOrNull { it.id == (list.active as? Source.Window)?.id }
                    ?.appName?.let { SafeText.label(it, 48) }?.takeIf { it.isNotBlank() }
                val action = if (app != null) "Use this device as $app’s microphone" else "Use this device as microphone"
                panel.copy(title = action, enabled = panel.enabled && !micPermissionInFlight)
            }
            else -> panel
        }
        row.render(shown, chooseApp = chooseAgain)
    }

    private fun writeIncomingClipboard(payload: ByteArray) {
        val text = clipboard.incoming(payload) ?: return
        val cm = getSystemService(ClipboardManager::class.java) ?: return
        val clip = ClipData.newPlainText("Text from Mac", text)
        clip.description.extras = android.os.PersistableBundle().apply {
            putBoolean("android.content.extra.IS_SENSITIVE", true)
        }
        cm.setPrimaryClip(clip)
    }

    private fun syncViewerClipboard() {
        clipboard.streaming = canSendViewerInput()
        val level = windowList?.clipboard.takeIf { clipboard.streaming }
        val wire = clipboard.onList(level, nowSeconds())
        if (wire != null) session?.send(Kind.CLIPBOARD, wire)
    }

    private fun pasteFromDevice() {
        if (!canSendViewerInput()) return
        if (!clipboard.share) {
            showClipboardDialog(thenPaste = false)
            return
        }
        if (!ClipboardWire.hostTakes(clipboard.hostLevel)) {
            AlertDialog.Builder(this)
                .setMessage(ClipboardWire.shareLabel(windowList?.scopedWindow == true, clipboard.hostLevel))
                .setPositiveButton("OK", null)
                .showSheet()
            return
        }
        val cm = getSystemService(ClipboardManager::class.java)
        val text = cm?.primaryClip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.text?.toString().orEmpty()
        val token = ByteArray(16).also { SecureRandom().nextBytes(it) }
        when (val result = clipboard.paste(text, nowSeconds(), token)) {
            is PasteResult.Send -> {
                session?.send(Kind.CLIPBOARD, result.payload)
                session?.send(Kind.PING, result.receipt)
            }
            PasteResult.OptIn -> showClipboardDialog(thenPaste = false)
            PasteResult.Empty -> tell("Nothing to paste.")
            PasteResult.TooLong -> tell("That clipboard text is too long.")
            PasteResult.Rate -> tell("Wait a moment, then paste again.")
            PasteResult.Unavailable -> tell(ClipboardWire.shareLabel(windowList?.scopedWindow == true, clipboard.hostLevel))
        }
    }

    private fun showClipboardDialog(thenPaste: Boolean) {
        if (!canSendViewerInput()) return
        val scoped = windowList?.scopedWindow == true
        val takes = ClipboardWire.hostTakes(clipboard.hostLevel)
        val label = ClipboardWire.shareLabel(scoped, clipboard.hostLevel)
        if (!takes) {
            showDockNotice(ViewerGlyph.CLIPBOARD, label)
            return
        }
        val layout = LinearLayout(this)
        layout.orientation = LinearLayout.VERTICAL
        layout.setPadding(dp(DesignTokens.Layout.GUTTER_DP), dp(DesignTokens.Space.MD_DP), dp(DesignTokens.Layout.GUTTER_DP), 0)
        fun clipboardSwitch(words: String, on: Boolean) = Switch(this).apply {
            text = words
            isChecked = on
            setTextColor(DesignTokens.Text.PRIMARY)
            GalaxyType.BODY.style(this)
            minHeight = dp(DesignTokens.MinTarget.ANDROID)
            SessionSheet.styleSwitch(this)
        }
        val share = clipboardSwitch(label, clipboard.share)
        val paste = clipboardSwitch("Paste on the Mac right away", store.pasteRightAway)
        layout.addView(share)
        layout.addView(paste, lp(top = DesignTokens.Space.XS_DP))
        AlertDialog.Builder(this)
            .setTitle(if (scoped) "Clipboard for this window" else "Clipboard")
            .setView(ScrollView(this).apply { addView(layout) })
            .setPositiveButton("Save") { _, _ ->
                if (!canSendViewerInput()) return@setPositiveButton
                store.shareClipboard = share.isChecked
                store.pasteRightAway = paste.isChecked
                clipboard.pasteRightAway = paste.isChecked
                val bytes = clipboard.setShare(share.isChecked, nowSeconds())
                if (bytes != null) session?.send(Kind.CLIPBOARD, bytes)
                if (thenPaste && share.isChecked) pasteFromDevice()
            }
            .setNegativeButton("Cancel", null)
            .showSheet()
            .apply {
                getButton(AlertDialog.BUTTON_POSITIVE)?.let { GalaxyStyles.button(it, ButtonHierarchy.PRIMARY) }
                getButton(AlertDialog.BUTTON_NEGATIVE)?.let { GalaxyStyles.button(it, ButtonHierarchy.TERTIARY) }
            }
    }

    private fun schedulePasteV() {
        pasteV?.let { main.removeCallbacks(it) }
        val bound = session ?: return
        val original = windowList ?: return
        val run = Runnable {
            val list = windowList ?: return@Runnable
            if (session !== bound || !canSendViewerInput() || !clipboard.share || !clipboard.streaming ||
                list.scopedWindow == true || list.launchID != original.launchID ||
                list.viewerModes?.generation != original.viewerModes?.generation ||
                list.scopedWindowSwitch != original.scopedWindowSwitch || list.active != original.active) return@Runnable
            val mods = Modifiers.COMMAND
            bound.input(Input.key(Shortcuts.HID_COMMAND_LEFT, true, mods), original.scopedWindowSwitch)
            bound.input(Input.key(Shortcuts.HID_V, true, mods), original.scopedWindowSwitch)
            bound.input(Input.key(Shortcuts.HID_V, false, mods), original.scopedWindowSwitch)
            bound.input(Input.key(Shortcuts.HID_COMMAND_LEFT, false, 0), original.scopedWindowSwitch)
        }
        pasteV = run
        main.postDelayed(run, (ClipboardWire.PASTE_DELAY_S * 1000).toLong())
    }

    private fun openMenus() {
        cancelWindowAction()
        if (menus.rows.isEmpty()) {
            tell(menus.note ?: "The Mac hasn't sent this app's menus.")
            return
        }
        showMenu(menus.app ?: "Menus", menus.rows, top = true)
    }

    private fun presentMenu(update: MenuUpdate) {
        if (receiveWindowAction(update)) return
        if (update is MenuUpdate.Items || update is MenuUpdate.Message) dismissQuitConfirm()
        else retireQuitIfStale()
        when (update) {
            is MenuUpdate.Top -> {
                streamView?.setRemoteMenusAvailable(menus.rows.isNotEmpty())
                if (menuDialog?.isShowing == true) showMenu(update.app ?: "Menus", update.rows, top = true)
            }
            is MenuUpdate.Items -> {
                val title = menus.rows.firstOrNull { it.id == update.id }?.title ?: "Menu"
                val emptyMessage = if (update.rows.isEmpty()) {
                    update.note ?: if (update.more > 0) "${update.more} more on the Mac" else MacMenus.NO_ITEMS
                } else null
                showMenu(title, update.rows, top = false, emptyMessage = emptyMessage)
            }
            is MenuUpdate.Message -> tell(update.text)
            is MenuUpdate.Pressed -> if (!update.ok) tell(update.note ?: "That item did not run.")
            MenuUpdate.Ignored -> {}
        }
    }

    private fun showMenu(title: String, rows: List<MenuRow>, top: Boolean, emptyMessage: String? = null) {
        val renderedSession = session
        val renderedScope = if (listedSession === renderedSession) windowList?.scopedWindowSwitch else null
        menuDialog?.dismiss()
        val listView = LinearLayout(this)
        listView.orientation = LinearLayout.VERTICAL
        val scroll = ScrollView(this)
        scroll.addView(listView)
        val builder = AlertDialog.Builder(this)
            .setTitle(title)
            .setView(scroll)
            .setNegativeButton(if (top) "Close" else "Back", null)
        if (emptyMessage != null) {
            val gutter = dp(DesignTokens.Layout.GUTTER_DP)
            builder.setCustomTitle(TextView(this).apply {
                text = title
                GalaxyType.TITLE.style(this)
                setTextColor(DesignTokens.Text.PRIMARY)
                setPaddingRelative(gutter, dp(DesignTokens.Space.MD_DP), gutter, 0)
                isAccessibilityHeading = true
            })
            listView.addView(TextView(this).apply {
                text = emptyMessage
                DiscoveryStyle.styleBody(this)
                setPaddingRelative(gutter, dp(DesignTokens.Space.SM_DP), gutter, dp(DesignTokens.Space.MD_DP))
            })
        }
        val dialog = builder.create()
        for (row in rows) {
            if (row.separator) {
                listView.addView(View(this).apply { setBackgroundColor(DesignTokens.Border.PRIMARY) },
                    LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(DesignTokens.Layout.HAIRLINE_DP)))
                continue
            }
            val t = TextView(this)
            t.text = when {
                row.keyLabel != null -> "${row.title}    ${row.keyLabel}"
                row.submenu -> "${row.title}  ›"
                else -> row.title
            }
            t.setPaddingRelative(dp(DesignTokens.Layout.GUTTER_DP), dp(DesignTokens.Space.SM_DP),
                dp(DesignTokens.Layout.GUTTER_DP), dp(DesignTokens.Space.SM_DP))
            t.minimumHeight = dp(DesignTokens.MinTarget.ANDROID)
            t.gravity = Gravity.CENTER_VERTICAL or Gravity.START
            GalaxyType.BODY.style(t)
            t.isEnabled = row.enabled
            if (!row.enabled) {
                t.setTextColor(DesignTokens.Text.TERTIARY)
            } else {
                // S6/C10: a destructive row keeps its word and takes text.error.
                t.setTextColor(if (QuitSharedApp.isQuit(row)) DesignTokens.Text.ERROR else DesignTokens.Text.PRIMARY)
                t.background = DiscoveryStyle.rowChrome(false, resources.displayMetrics.density)
                t.setOnClickListener {
                    dialog.dismiss()
                    val scopeNow = if (listedSession === renderedSession) windowList?.scopedWindowSwitch else null
                    if (session !== renderedSession || scopeNow != renderedScope) {
                        dismissQuitConfirm()
                        tell(MacMenus.CHANGED)
                        return@setOnClickListener
                    }
                    if (QuitSharedApp.isQuit(row)) {
                        confirmQuit(row, renderedSession, renderedScope)
                        return@setOnClickListener
                    }
                    dismissQuitConfirm()
                    cancelWindowAction()
                    if (row.submenu) {
                        val live = liveQuit()
                        val opted = QuitSharedApp.optIn(row, live) &&
                            live.session === renderedSession && live.scope == renderedScope
                        val fetch = menus.open(row, quitSharedApp = opted)
                        if (fetch == null) tell(menus.note ?: MacMenus.CHANGED)
                        else session?.sendJson(Kind.FETCH_MENU, WindowPicker.scopedPayload(fetch, renderedScope))
                    } else {
                        when (val press = menus.choose(row)) {
                            is MenuPress.Send -> session?.sendJson(Kind.PRESS_MENU_ITEM, WindowPicker.scopedPayload(press.body, renderedScope))
                            is MenuPress.Refused -> tell(press.note)
                        }
                    }
                }
            }
            listView.addView(t)
        }
        menuDialog = dialog
        GalaxyChrome.show(dialog, sheet = true, anchor = window.decorView, workspace = ::dialogWorkspace)
        if (!top) {
            dialog.getButton(AlertDialog.BUTTON_NEGATIVE).setOnClickListener {
                dialog.dismiss()
                openMenus()
            }
        }
    }

    private fun requestWindowAction(renderedList: WindowList, renderedStamp: Long, quit: Boolean) {
        cancelWindowAction()
        dismissQuitConfirm()
        val bound = session
        val live = liveQuit()
        val heading = menus.rows.firstOrNull { it.id == "1000" && QuitSharedApp.isWindowMenu(it) }
        if (bound == null || listedSession !== bound || fieldStamp != renderedStamp ||
            live.scope != renderedList.scopedWindowSwitch || live.launchID != renderedList.launchID ||
            live.windowId != (renderedList.active as? Source.Window)?.id ||
            heading == null || !QuitSharedApp.optIn(heading, live)) {
            tell("The Mac isn’t offering controls for this shared window. Open Menus to check for a dialog.")
            return
        }
        val menuID = heading.id ?: return
        val fetch = menus.open(heading, quitSharedApp = quit)
        val token = fetch?.get("token") as? Int
        if (fetch == null || token == null) {
            tell(menus.note ?: MacMenus.CHANGED)
            return
        }
        val request = DirectWindowAction(bound, live, quitForegroundEpoch, token, menuID, quit)
        directWindowAction = request
        val expiry = Runnable {
            if (directWindowAction !== request) return@Runnable
            cancelWindowAction()
            if (inForeground && !isFinishing && !isDestroyed) {
                tell("The Mac didn’t return this window’s controls. Try again.")
            }
        }
        request.timeout = expiry
        main.postDelayed(expiry, 8_000L)
        val payload = Json.bytes(WindowPicker.scopedPayload(fetch, live.scope))
        bound.send(Kind.FETCH_MENU, payload) {
            directWindowAction === request && windowActionWireCurrent(request)
        }
    }

    private fun windowActionIsCurrent(request: DirectWindowAction): Boolean {
        val live = liveQuit()
        return directWindowAction === request && request.foregroundEpoch == quitForegroundEpoch &&
            request.owner === session && !request.owner.isEnded &&
            live.session === request.live.session && live.scope == request.live.scope &&
            live.launchID == request.live.launchID && live.windowId == request.live.windowId &&
            live.app == request.live.app && live.menuApp == request.live.menuApp &&
            live.menuVersion == request.live.menuVersion && !live.stale && live.foreground &&
            live.authorized && !live.locked && live.paired && !live.ended
    }

    private fun windowActionWireCurrent(request: DirectWindowAction): Boolean {
        val list = request.owner.windowList ?: return false
        val windowID = request.live.windowId ?: return false
        return request.foregroundEpoch == quitForegroundEpoch && session === request.owner &&
            !request.owner.isEnded && request.owner.target.pin != null && !request.owner.target.plain &&
            QuitSharedApp.authorized(list, paired = true) &&
            list.scopedWindowSwitch == request.live.scope && list.launchID == request.live.launchID &&
            list.active == Source.Window(windowID)
    }

    private fun receiveWindowAction(update: MenuUpdate): Boolean {
        val request = directWindowAction ?: return false
        if (update is MenuUpdate.Ignored || update is MenuUpdate.Pressed) return false
        if (!windowActionIsCurrent(request)) {
            cancelWindowAction()
            return update is MenuUpdate.Items || update is MenuUpdate.Message
        }
        if (update is MenuUpdate.Top) return false
        if (update is MenuUpdate.Message) {
            cancelWindowAction()
            tell(update.text)
            return true
        }
        if (update !is MenuUpdate.Items) return false
        val row = update.rows.firstOrNull {
            if (request.quit) QuitSharedApp.isQuit(it)
            else it.title == "Close Shared Window" && it.action == null &&
                !it.separator && !it.submenu && it.enabled && it.id != null
        }
        val current = update.id == request.menuID && !update.stale &&
            row?.version == request.live.menuVersion &&
            windowActionIsCurrent(request)
        cancelWindowAction()
        if (!current || row == null) {
            tell(update.note ?: "The Mac isn’t offering this action for the shared window.")
            return true
        }
        if (request.quit) {
            confirmQuit(row, request.owner, request.live.scope)
        } else {
            when (val press = menus.choose(row)) {
                is MenuPress.Refused -> tell(press.note)
                is MenuPress.Send -> {
                    val payload = Json.bytes(WindowPicker.scopedPayload(press.body, request.live.scope))
                    request.owner.send(Kind.PRESS_MENU_ITEM, payload) {
                        windowActionWireCurrent(request)
                    }
                }
            }
        }
        return true
    }

    private fun cancelWindowAction() {
        val request = directWindowAction ?: return
        directWindowAction = null
        request.timeout?.let { main.removeCallbacks(it) }
        menus.cancelOpen(request.token)
    }

    private fun confirmQuit(row: MenuRow, renderedSession: Session?, renderedScope: String?) {
        val live = liveQuit()
        if (live.session !== renderedSession || live.scope != renderedScope) {
            tell(MacMenus.CHANGED)
            return
        }
        val captured = QuitSharedApp.capture(row, live)
        if (captured == null) {
            tell(MacMenus.CHANGED)
            return
        }
        dismissQuitConfirm()
        val request = quitRequest
        val shownAt = quitForegroundEpoch
        quitCapture = captured
        quitRow = row
        if (isFinishing || isDestroyed) {
            dismissQuitConfirm()
            return
        }
        val dialog = AlertDialog.Builder(this)
            .setTitle(QuitSharedApp.CONFIRM_TITLE)
            .setMessage(QuitSharedApp.confirmMessage(captured.menuApp))
            .setPositiveButton(QuitSharedApp.CONFIRM_BUTTON) { _, _ ->
                if (request != quitRequest) return@setPositiveButton
                if (shownAt != quitForegroundEpoch || !QuitSharedApp.stillCurrent(captured, liveQuit(), row)) {
                    tell(MacMenus.CHANGED)
                    if (request == quitRequest) dismissQuitConfirm()
                    return@setPositiveButton
                }
                when (val press = menus.choose(row)) {
                    is MenuPress.Send -> {
                        if (request != quitRequest) return@setPositiveButton
                        dismissQuitConfirm()
                        sendQuitPress(captured, row, press.body)
                    }
                    is MenuPress.Refused -> {
                        tell(press.note)
                        if (request == quitRequest) dismissQuitConfirm()
                    }
                }
            }
            .setNegativeButton("Cancel") { _, _ ->
                if (request == quitRequest) dismissQuitConfirm()
            }
            .setOnCancelListener {
                if (request == quitRequest) dismissQuitConfirm()
            }
            .create()
        quitDialog = dialog
        GalaxyChrome.show(dialog, sheet = true, anchor = window.decorView, workspace = ::dialogWorkspace)
    }

    private fun sendQuitPress(captured: QuitSharedApp.Capture, row: MenuRow, body: Map<String, Any?>) {
        val bound = session
        val paired = bound != null && bound.target.pin != null && !bound.target.plain
        if (bound == null || bound !== captured.session || bound.isEnded ||
            !QuitSharedApp.stillCurrent(captured, liveQuit(), row) ||
            !QuitSharedApp.wireStill(captured, bound.windowList, paired)) {
            tell(MacMenus.CHANGED)
            return
        }
        val epoch = quitForegroundEpoch
        val payload = Json.bytes(WindowPicker.scopedPayload(body, captured.scope))
        bound.send(Kind.PRESS_MENU_ITEM, payload) {
            epoch == quitForegroundEpoch && session === bound && !bound.isEnded &&
                QuitSharedApp.wireStill(captured, bound.windowList, paired = bound.target.pin != null && !bound.target.plain)
        }
    }

    private fun liveQuit(): QuitSharedApp.Live {
        val bound = session
        val list = if (bound != null && listedSession === bound) windowList else null
        val paired = bound != null && bound.target.pin != null && !bound.target.plain
        val keyguard = getSystemService(KeyguardManager::class.java)?.isKeyguardLocked == true
        return QuitSharedApp.Live(
            session = bound,
            ended = bound == null || bound.isEnded || !sessionLive,
            paired = paired,
            foreground = inForeground && !isFinishing && !isDestroyed,
            locked = list?.locked == true || list?.offConsole == true || keyguard,
            scope = list?.scopedWindowSwitch,
            launchID = list?.launchID,
            windowId = (list?.active as? Source.Window)?.id,
            app = QuitSharedApp.appKey(list),
            menuApp = menus.app,
            menuVersion = menus.version,
            stale = menus.stale,
            authorized = QuitSharedApp.authorized(list, paired && !bound.isEnded),
        )
    }

    private fun retireQuitIfStale() {
        val captured = quitCapture ?: return
        val row = quitRow ?: return dismissQuitConfirm()
        if (!QuitSharedApp.stillCurrent(captured, liveQuit(), row)) dismissQuitConfirm()
    }

    private fun dismissQuitConfirm() {
        cancelWindowAction()
        quitRequest++
        quitCapture = null
        quitRow = null
        val dialog = quitDialog ?: return
        quitDialog = null
        dialog.setOnCancelListener(null)
        dialog.dismiss()
    }

    private fun AlertDialog.Builder.showSheet() = GalaxyChrome.show(create(), sheet = true, anchor = window.decorView, workspace = ::dialogWorkspace)

    private fun isSoundCheckCurrent(bound: Session, scope: String): Boolean =
        session === bound && listedSession === bound && inForeground && !stopped &&
            bound.sessionCheckScope() == scope && windowList?.scopedWindowSwitch == scope

    private fun checkSessionSound() {
        val bound = session ?: return
        val scope = bound.sessionCheckScope() ?: return
        if (!isSoundCheckCurrent(bound, scope)) return
        val appAudio = when (audio?.takeIf { it.session === bound }?.recentOutput(scope)) {
            true -> "Recent shared app audio reached this device."
            false -> "No recent app audio reached this device. Play sound in the shared app and check again."
            null -> "Shared app audio is off or still connecting."
        }
        val request = java.util.UUID.randomUUID().toString()
        val checking = AlertDialog.Builder(this).setTitle("Sound Check")
            .setMessage(appAudio + "\n\nChecking the Mac’s microphone route…")
            .setNegativeButton("Close", null)
            .setPositiveButton("Copy Diagnostics", null)
            .create()
        soundCheckDialog?.dismiss()
        soundCheckDialog = checking
        GalaxyChrome.show(checking, sheet = true, anchor = window.decorView, workspace = ::dialogWorkspace)
        val copy = checking.getButton(AlertDialog.BUTTON_POSITIVE)
        copy.isEnabled = false
        var verified: String? = null
        val receive: (Session, SessionCheck) -> Unit = { owner, status ->
            if (owner === bound && status.scope == scope && status.request == request && checking.isShowing) {
                verified = status.microphoneResult
                checking.setMessage(appAudio + "\n\n" + verified.orEmpty())
                copy.isEnabled = verified != null
            }
        }
        soundCheckReply = receive
        checking.setOnDismissListener {
            if (soundCheckDialog === checking) soundCheckDialog = null
            if (soundCheckReply === receive) soundCheckReply = null
        }
        copy.setOnClickListener {
            val mic = verified
            if (mic != null && isSoundCheckCurrent(bound, scope)) {
                getSystemService(ClipboardManager::class.java)
                    ?.setPrimaryClip(ClipData.newPlainText("AppShare sound check", "$appAudio\n$mic"))
            }
            checking.dismiss()
        }
        bound.checkMicrophone(scope, request)
        main.postDelayed({
            if (checking.isShowing && verified == null) {
                val result = if (isSoundCheckCurrent(bound, scope)) "The Mac didn’t answer the microphone check. Try again."
                    else "The shared window changed. Run the check again."
                checking.setMessage(appAudio + "\n\n" + result)
                if (soundCheckReply === receive) soundCheckReply = null
            }
        }, 1_500)
    }

    // ---------------------------------------------------------------- The Mac's Dock (kind 218)

    /** Ask the Mac for its Dock as it is now: on each opening of the Dock (spaced), and on a new viewer mode. */
    private fun requestMacDock(force: Boolean) {
        val bound = session ?: return
        if (!inForeground || streamView == null) return
        if (!macDock.request(SystemClock.uptimeMillis(), force)) return
        if (!bound.sendMacDock(MacDock.requestBody())) macDock.requestUnsent()
    }

    /**
     * One tap on a Dock app. Full Screen Mirror: the Mac opens or brings up the app in the live picture, under the
     * control grant the view checked. Windows mode: a window choice, covered as one until the Mac answers.
     */
    private fun openMacDockApp(offer: String, id: String, windows: Boolean): Boolean {
        val bound = session ?: return false
        if (!inForeground || windowList?.locked == true || pendingViewerMode != null) return false
        if (windows != (activeViewerMode == ViewerMode.WINDOWS)) return false
        if (!windows && activeViewerMode != ViewerMode.MIRROR) return false
        // A Mirror tap names the control grant it was made under, so the Mac refuses it after Stop Control.
        val control = if (windows) null else {
            val grant = currentMirrorInputGrant()?.takeIf(::presentsMirrorGrant)
            grant?.capture?.controlScope ?: run {
                tell("Start Control to open apps from the Dock.")
                return false
            }
        }
        val body = MacDock.openBody(offer, id, control, choose = true) ?: return false
        val now = SystemClock.uptimeMillis()
        val opening = macDock.open(offer, id, windows, now) ?: return false
        if (!bound.sendMacDock(body)) {
            macDock.abandon(opening)
            return false
        }
        if (windows) {
            macDockOpenedFrom = windowList?.active
            closeChooser()
            streamView?.showSwitching(true)
        }
        cancelMacDockWait()
        val wait = Runnable {
            macDockWait = null
            if (macDock.opening != opening) return@Runnable
            macDock.abandon(opening)
            if (opening.windows) streamView?.showSwitching(false)
            if (inForeground) tell("The Mac didn’t answer in time. Try ${opening.name} again.")
        }
        macDockWait = wait
        main.postDelayed(wait, MacDockState.OPEN_WAIT_MS)
        return true
    }

    /** The pick from "Which <name>?". [control] is read fresh, as [openMacDockApp] reads it. Cancel never calls this. */
    private fun openMacDockCopy(offer: String, id: String, name: String, windows: Boolean): Boolean {
        val bound = session ?: return false
        if (!inForeground || windowList?.locked == true || pendingViewerMode != null) return false
        if (windows != (activeViewerMode == ViewerMode.WINDOWS)) return false
        if (!windows && activeViewerMode != ViewerMode.MIRROR) return false
        val control = if (windows) null else {
            val grant = currentMirrorInputGrant()?.takeIf(::presentsMirrorGrant)
            grant?.capture?.controlScope ?: run {
                tell("Start Control to open apps from the Dock.")
                return false
            }
        }
        val body = MacDock.openCopyBody(offer, id, control) ?: return false
        val now = SystemClock.uptimeMillis()
        val opening = macDock.openCopy(offer, id, name, windows, now) ?: return false
        if (!bound.sendMacDock(body)) {
            macDock.abandon(opening)
            return false
        }
        if (windows) {
            macDockOpenedFrom = windowList?.active
            closeChooser()
            streamView?.showSwitching(true)
        }
        cancelMacDockWait()
        val wait = Runnable {
            macDockWait = null
            if (macDock.opening != opening) return@Runnable
            macDock.abandon(opening)
            if (opening.windows) streamView?.showSwitching(false)
            if (inForeground) tell("The Mac didn’t answer in time. Try ${opening.name} again.")
        }
        macDockWait = wait
        main.postDelayed(wait, MacDockState.OPEN_WAIT_MS)
        return true
    }

    private fun receivedMacDock(message: MacDock.Message) {
        when (message) {
            is MacDock.Message.CatalogMessage -> {
                macDock.received(message.catalog)
                streamView?.setMacDock(macDock.catalog, macDock.icons)
            }
            is MacDock.Message.ResultMessage -> {
                val opening = macDock.result(message.result) ?: return
                cancelMacDockWait()
                if (opening.windows) streamView?.showSwitching(false)
                val choose = message.result.choose
                if (choose != null) {
                    if (inForeground) showMacDockCopies(opening, choose)
                    requestMacDock(force = true)
                    return
                }
                if (!message.result.opened && inForeground) {
                    tell(message.result.note ?: "Couldn’t open ${opening.name}.")
                }
                requestMacDock(force = true)
            }
        }
    }

    /** "Which <name>?", one row per copy. Cancel sends nothing. The current share was already restored. */
    private fun showMacDockCopies(opening: MacDockState.Opening, choose: MacDock.Copies) {
        dismissMacDockCopies()
        val rows = choose.copies
        val adapter = object : ArrayAdapter<MacDock.Copy>(this, android.R.layout.simple_list_item_2, android.R.id.text1, rows) {
            override fun getView(position: Int, convertView: android.view.View?, parent: android.view.ViewGroup): android.view.View {
                val view = super.getView(position, convertView, parent)
                val copy = rows[position]
                view.findViewById<TextView>(android.R.id.text1).text = copy.label
                view.findViewById<TextView>(android.R.id.text2).text = macDockCopyDetail(copy)
                return view
            }
        }
        macDockCopyDialog = AlertDialog.Builder(this)
            .setTitle("Which ${opening.name}?")
            .setAdapter(adapter) { _, index ->
                val copy = rows.getOrNull(index) ?: return@setAdapter
                openMacDockCopy(choose.offer, copy.id, opening.name, opening.windows)
            }
            .setNegativeButton("Cancel", null)
            .setOnDismissListener { dialog -> if (macDockCopyDialog === dialog) macDockCopyDialog = null }
            .showSheet()
    }

    private fun macDockCopyDetail(copy: MacDock.Copy): String {
        val time = android.text.format.DateFormat.getTimeFormat(this).format(java.util.Date(copy.launched * 1000L))
        val part = copy.detail?.takeIf { it.isNotBlank() } ?: "No open window"
        return "Opened $time · $part"
    }

    private fun dismissMacDockCopies() {
        val dialog = macDockCopyDialog ?: return
        macDockCopyDialog = null
        dialog.dismiss()
    }

    private fun cancelMacDockWait() {
        macDockWait?.let { main.removeCallbacks(it) }
        macDockWait = null
    }

    private fun tell(message: String) {
        AlertDialog.Builder(this).setMessage(message).setPositiveButton("OK", null).showSheet()
    }

    // ---------------------------------------------------------------- Helpers

    private fun dp(v: Int) = (v * resources.displayMetrics.density).toInt()

    private fun lp(top: Int = 0, bottom: Int = 0) =
        LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
            topMargin = dp(top); bottomMargin = dp(bottom)
        }

    private data class PickerPreviewRequest(val owner: Session, val windowPreviews: Boolean, val offscreenPreviews: Boolean)

    private data class PendingViewerMode(val mode: ViewerMode, val offer: ViewerModes.State, val timeout: Runnable)
    private data class MirrorGrant(val bound: Session, val capture: MirrorCapture)
    private data class PendingMirrorFocus(val bound: Session, val wait: MirrorFocusWait, val timeout: Runnable)
    private data class PendingMirrorSpace(val offer: ViewerModes.Spaces, val id: String, val note: String?, val timeout: Runnable)
    private data class PendingMirrorWorkspace(val bound: Session, val display: String, val id: String, val revision: String,
                                              var previousNote: String?, val timeout: Runnable)
    private data class PendingMirrorChange(
        val bound: Session, val offer: ViewerModes.State, val before: MirrorCapture,
        val display: String, val control: Boolean?, val timeout: Runnable,
    ) {
        fun awaitingDisplay(list: WindowList): Boolean {
            val modes = list.viewerModes ?: return false
            return display != before.display && list.launchID == before.launchID && list.scopedWindow == true &&
                modes.active == null && ViewerMode.MIRROR.id in modes.offered && modes.note == null
        }
    }

    private data class QueuedPickerRefresh(
        val owner: Session,
        val launchID: String?,
        val showPreviews: Boolean,
        val readyOffer: String? = null,
    )

    companion object {
        private const val VIEWER_MODE_TIMEOUT_MS = 12_000L
        private const val TAG = "AppShare"
        private const val REQUEST_NETWORK_PAIR = 0x4E50
        private const val REQUEST_LAN_PAIR = 0x4C41
        private const val REQUEST_PERMISSION_GUIDE = 0x5047
        private const val REQUEST_SAVE_FILE = 0x4653
        private const val LAN_HOLD_MS = 15_000L
        private const val OFFER_MS = 90_000L
        private const val BACKGROUND_HOLD_MS = 300_000L
    }
}

/** The version this app tells the Mac in its hello: the package's own. */
object BuildInfo {
    @Volatile var VERSION = BuildConfig.VERSION_NAME
        private set
    @Volatile var BUILD = BuildConfig.VERSION_CODE.toString()
        private set

    fun version(context: Context): String {
        try {
            val info = context.packageManager.getPackageInfo(context.packageName, 0)
            VERSION = info.versionName ?: VERSION
            BUILD = info.longVersionCode.toString()
        } catch (_: Exception) {}
        return VERSION
    }
}

@Suppress("unused")
private fun Context.unused() = Unit
