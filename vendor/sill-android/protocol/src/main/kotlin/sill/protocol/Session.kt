package sill.protocol

import java.io.IOException
import java.io.OutputStream
import java.net.Socket
import java.nio.ByteBuffer
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.Semaphore
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference

/** Where a session goes and how it is trusted. */
data class Target(
    val host: String,
    val port: Int,
    /** The Mac's key to pin, or null for a door that lets any device in (Require pairing off). */
    val pin: ByteArray?,
    /** A plain TCP door (SillHost without --pairing): no TLS at all. */
    val plain: Boolean = false,
) {
    override fun equals(other: Any?) = other is Target && other.host == host && other.port == port &&
        other.plain == plain && (other.pin?.contentEquals(pin ?: ByteArray(0)) ?: (pin == null))
    override fun hashCode() = host.hashCode() * 31 + port
}

/** What a session tells its owner. Called on the session's reader thread unless noted. */
interface SessionListener {
    fun onConnected(session: Session) {}
    fun onWindowList(list: WindowList) {}
    fun onParameterSets(sets: ParameterSets) {}
    fun onFrame(payload: ByteArray, keyframe: Boolean, hostTimestamp: Double) {}
    fun onThumbnail(windowID: Long, jpeg: ByteArray) {}
    /** Kind 213. [shot] is already limited to the current paired foreground window list. */
    fun onSessionThumbnail(shot: SessionThumbnails.Shot) {}
    fun onPickerPreview(shot: PickerPreviews.Shot) {}
    /** Kind 218 from a Mac that advertises it: its Dock's apps, or the answer to opening one. */
    fun onMacDock(message: MacDock.Message) {}
    fun onAppIcon(bundleID: String, png: ByteArray) {}
    fun onAppList(apps: List<AppInfo>) {}
    fun onHostSettings(state: Map<String, Any?>) {}
    fun onAudio(payload: ByteArray) {}
    fun onAudioFence() {}
    fun onSessionCheck(status: SessionCheck) {}
    /** Kind 32 from the Mac. The payload is only valid for this call. */
    fun onClipboard(payload: ByteArray) {}
    /** Kind 24, the streamed app's menus. */
    fun onMacMenu(payload: ByteArray) {}
    /**
     * Kind 201 from the Mac, `{token, outcome}`. The payload is only valid for this call.
     * A device → host insert is not delivered here.
     */
    fun onScopedFieldEdit(payload: ByteArray) {}
    fun onInlineFieldEdit(ack: InlineField.Ack) {}
    fun onScopedFieldFocus(hint: ScopedFieldFocus) {}
    /** Kind 219 `open` or `result` for the current list's slider scope ([ScopedSlider.scope]). */
    fun onScopedSlider(message: ScopedSlider) {}
    /** Every pong, including an 8-byte time ping and a Paste's 16-byte receipt. */
    fun onPong(payload: ByteArray) {}
    /**
     * A host message this viewer does not handle (tick, cursor, pointer, and kinds added
     * later). Called on the reader thread. The payload is only valid for this call.
     */
    fun onOther(kind: Int, payload: ByteArray) {}
    /**
     * Kind 206. The payload is only valid for this call. It is the sign-in frame, not a picture
     * or an input event, and it does not mean the Mac is unlocked.
     */
    fun onScreenSignIn(payload: ByteArray) {}
    /** Kind 209: explicit Mac → Galaxy file transfer message. The payload is only valid for this call. */
    fun onFileTransfer(payload: ByteArray) {}
    fun onMacTerminal(event: MacTerminal.Event) {}
    /** Kind 220. The payload is only valid for this call. A decline is an empty result, never a password. */
    fun onApproval(frame: ByteArray) {}
    /** Once, at the end. [goodbye] when the Mac said why; [error] for anything else. */
    fun onEnded(goodbye: Goodbye?, error: Throwable?) {}
}

/**
 * One session with a Mac (ALPN sill/1, or a plain door): the hello first, then a viewport that
 * does not ask the host to fit the shared window. A later viewport sets `fitSharedWindow` only
 * after this session's own list says `scopedViewport` 1. The Mac sends its window list and
 * starts streaming once something is selected. Liveness is the
 * device's: a ping every 0.25 s, and no byte for max(6 s, 4 × the worst round trip) ends it.
 */
class Session(
    val target: Target,
    private val identity: DeviceIdentity,
    private val deviceName: String,
    private val appVersion: String,
    private val build: String,
    private val listener: SessionListener,
    private val scopedAudio: Boolean = false,
    macTerminalSupported: Boolean = false,
) {
    private val paired = target.pin != null && !target.plain
    private val canListenForAudio = scopedAudio && paired
    private val supportsMacTerminal = macTerminalSupported && paired
    @Volatile private var supportsViewerModes = false
    @Volatile private var viewerModeForeground = true
    private val viewerModeEpoch = AtomicLong()
    private val viewerModeLock = Any()
    @Volatile private var retiredAutomaticMirrorScope: String? = null
    @Volatile private var closingWithGoodbye = false
    @Volatile var windowList: WindowList? = null
        private set
    @Volatile private var scopedPictureScope: String? = null
    @Volatile private var terminalGrantEpoch = 0L
    @Volatile private var fieldTapEpoch = 0L
    @Volatile private var terminalExtrasEpoch = 0L
    @Volatile var rttMs: Int = -1
        private set
    /** The Mac's key this session saw (the pin, or the key an open door presented). */
    @Volatile var macFingerprint: ByteArray? = null
        private set

    private var socket: Socket? = null
    private var out: OutputStream? = null
    private val writer = Executors.newSingleThreadExecutor { r -> Thread(r, "sill-writer").apply { isDaemon = true } }
    private val timers: ScheduledExecutorService = Executors.newSingleThreadScheduledExecutor { r -> Thread(r, "sill-timers").apply { isDaemon = true } }
    private val ended = AtomicBoolean(false)
    private val macTerminalLock = Any()
    private val macTerminalWrites = Semaphore(32)
    private var macTerminalInputEpoch = 0L
    private var macTerminalInputForeground = true
    private class TerminalRequest(val id: UUID, val resumable: Boolean, val attachment: MacTerminal.Attachment?) {
        var openSent = false
        var opened = false
        var exited = false
    }
    private var macTerminal: TerminalRequest? = null
    private val signInInteractions = Semaphore(16)
    private data class SignInGrant(val token: String, val launchID: String?)
    private val interactiveSignInGrant = AtomicReference<SignInGrant?>()
    private class SignInHandoff(val grant: SignInGrant) {
        var received = false
        var pictureAcknowledged = false
        var unlocked = false
        var revoked = false
    }
    private val signInHandoffLock = Any()
    private var signInHandoff: SignInHandoff? = null
    @Volatile private var lastReceived = System.nanoTime()
    @Volatile private var backgroundPaused = false
    @Volatile private var scopedFieldFocus: ScopedFieldFocus? = null

    fun scopedFieldFocusForPicture(): ScopedFieldFocus? {
        val hint = scopedFieldFocus ?: return null
        val windowScope = ScopedFieldFocus.scope(windowList)
        if (windowScope != null) return hint.takeIf { windowScope == it.scope && pictureInputCurrent(it.scope) }
        return hint.takeIf { ScopedFieldFocus.mirrorControlScope(windowList) == it.scope }
    }
    @Volatile private var goodbye: Goodbye? = null
    @Volatile private var connectedAt = 0L

    // Once-a-second measurements, for the Mac's log and its menu (kind 12).
    private val statsLock = Any()
    private var framesThisSecond = 0
    private val frameAges = ArrayList<Int>()
    private val rtts = ArrayList<Int>()
    @Volatile private var worstRtt = 0
    /** The slowest round trip seen on this connection, in milliseconds, or 0 before the first pong. */
    val worstRttMs: Int get() = worstRtt
    @Volatile var lastFps = 0
        private set

    // The Desktop when nothing streams (StreamClient's rule): at once, or 2 s after a watched window
    // closed unless the person picked something meanwhile; at most every 10 s.
    @Volatile private var lastAutoDesktop = 0L
    @Volatile private var lastPick = 0L
    @Volatile var autoDesktop = true

    /**
     * Dials and handshakes; blocks. Throws on failure (Tls.PinRefused among them).
     * [prepared] is a loopback socket that already has the embedded preamble. LAN dials pass null.
     */
    fun connect(prepared: Socket? = null, directTimeoutMs: Int = Tls.DIAL_TIMEOUT_MS) {
        val conn = when {
            prepared != null -> Tls.handshake(prepared, identity, Tls.SESSION_ALPN, target.pin, Tls.EMBEDDED_HANDSHAKE_MS)
            target.plain -> Tls.connectPlain(target.host, target.port)
            else -> Tls.connect(target.host, target.port, identity, Tls.SESSION_ALPN, target.pin, directTimeoutMs,
                shareTimeout = directTimeoutMs < Tls.DIAL_TIMEOUT_MS)
        }
        macFingerprint = conn.macFingerprint
        connectedAt = System.nanoTime()
        socket = conn.socket
        out = conn.socket.getOutputStream()
        supportsViewerModes = paired && prepared == null && conn.macFingerprint != null
        // The hello is the first message of every session connection.
        sendJson(Kind.HELLO, helloPayload())
    }

    /** What this connection's hello offers, once [supportsViewerModes] is known for it. */
    internal fun helloPayload(): Map<String, Any?> =
        Payloads.hello(appVersion, build, deviceName, scopedAudio = canListenForAudio,
            scopedScroll = paired, scopedDivider = paired, screenSignIn = paired, inlineBackspace = paired,
            terminalInputFeedback = paired, scopedFieldContinuation = paired, terminalKeyExtras = paired,
            scopedMicSetup = paired, inlineLiteralInput = paired, scopedFieldTap = paired, scopedSlider = paired, inlineSubmit = paired,
            scopedSiblingFollow = paired, scopedWindowSwitch = paired, scopedFieldFocus = paired, compactQuality = paired,
            fileReceive = paired, macTerminal = supportsMacTerminal, virtualDesktop = paired, sessionCheck = paired,
            sessionThumbnails = paired, viewerModes = supportsViewerModes, mirrorAutomaticControl = supportsViewerModes,
            approval = paired && ApprovalAttestation.canAdvertise())

    /** Starts the reader and the timers; call after [connect], with the first viewport. */
    fun start(viewport: Map<String, Any?>) {
        if (ended.get()) return          // refused or closed already (the hello's write can end it)
        sendJson(Kind.VIEWPORT, viewport)
        lastReceived = System.nanoTime()
        Thread({ readLoop() }, "sill-reader").apply { isDaemon = true }.start()
        try {
            timers.scheduleAtFixedRate({ ping() }, 0, 250, TimeUnit.MILLISECONDS)
            timers.scheduleAtFixedRate({ stats() }, 1, 1, TimeUnit.SECONDS)
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            return                       // it ended meanwhile; onEnded has said why
        }
        listener.onConnected(this)
    }

    // --- Sending ---

    fun send(kind: Int, payload: ByteArray = ByteArray(0), stillAllowed: () -> Boolean = { true }) {
        enqueueSend(kind, payload, stillAllowed)
    }

    private fun enqueueSend(kind: Int, payload: ByteArray, stillAllowed: () -> Boolean): Boolean {
        val bytes = Wire.encode(kind, payload)
        return try {
            writer.execute {
                if (!stillAllowed()) return@execute
                try {
                    out?.write(bytes)
                    out?.flush()
                } catch (e: IOException) {
                    end(null, e)
                }
            }
            true
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            false
        }
    }

    fun sendJson(kind: Int, value: Any?) = send(kind, Json.bytes(value))

    /** Returns whether the request joined the writer queue. The Mac confirms it on its list. */
    fun requestViewerMode(
        mode: String,
        state: ViewerModes.State,
        display: String? = null,
        control: Boolean? = null,
    ): Boolean {
        val epoch = viewerModeEpoch.get()
        val launch = windowList?.launchID
        val hasMirrorOptions = display != null || control != null
        val allowed = {
            val list = windowList
            val offer = list?.viewerModes
            viewerModesCurrent(list) &&
                list?.launchID == launch && offer != null && offer == state && mode in offer.offered &&
                (!hasMirrorOptions || (admitsViewerMirror(list) && offer.mirror?.let { mirror ->
                    (control != true || mirror.canControl) && (display == null || mirror.displays.any { it.id == display })
                } == true)) &&
                viewerModeEpoch.get() == epoch
        }
        if (!allowed()) return false
        val request = ViewerModes.request(state.generation, mode, display, control) ?: return false
        return enqueueSend(Kind.VIEWER_MODE, request, allowed)
    }

    private fun viewerModesCurrent(list: WindowList?, requireForeground: Boolean = true): Boolean =
        list != null && list === windowList && paired && supportsViewerModes && (!requireForeground || viewerModeForeground) &&
            !backgroundPaused && !ended.get() && !closingWithGoodbye && goodbye == null &&
            list.locked != true && list.offConsole != true

    /** A scoped Desktop picture belongs to the current negotiated Mirror list. */
    fun admitsViewerMirror(list: WindowList?): Boolean {
        return list != null && viewerModesCurrent(list) && list.scopedWindow == true &&
            list.active == Source.Desktop && list.viewerModes?.active == "mirror"
    }

    /** An automatic grant that was retired on pause cannot be reused on resume. */
    fun admitsViewerMirrorControl(list: WindowList?): Boolean {
        val mirror = list?.viewerModes?.mirror ?: return false
        val scope = mirror.controlScope ?: return false
        return mirror.canControl && admitsViewerMirror(list) &&
            (!mirror.automaticControl || scope != retiredAutomaticMirrorScope)
    }

    /** Queues kind 8 events for the current Mirror grant while the caller owns its rendered picture. */
    fun sendViewerMirrorInput(
        expected: ViewerModes.State,
        events: List<Map<String, Any?>>,
        stillCurrent: () -> Boolean,
    ): Boolean {
        val scope = expected.mirror?.controlScope ?: return false
        val current = mirrorControlFence(expected, stillCurrent) ?: return false
        if (events.size !in 1..ViewerModes.MAX_MIRROR_INPUT_EVENTS || !current()) return false
        val frames = events.map { event ->
            Wire.encode(Kind.INPUT, ViewerModes.mirrorInput(event, scope) ?: return false)
        }
        if (!current()) return false
        return try {
            writer.execute {
                try {
                    val sink = out ?: return@execute
                    var wrote = false
                    for (frame in frames) {
                        if (!current()) break
                        sink.write(frame)
                        wrote = true
                    }
                    if (wrote) sink.flush()
                } catch (e: IOException) {
                    end(null, e)
                }
            }
            true
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            false
        }
    }

    /** Focus only a choice from the current Mirror catalog under its rendered control grant. */
    fun focusViewerMirrorWindow(
        expected: ViewerModes.State, offer: String, choice: WindowPicker.Choice, stillCurrent: () -> Boolean,
    ): Boolean {
        val picker = windowList?.windowPicker ?: return false
        if (!picker.supportsMirrorFocus || picker.phase != WindowPicker.Phase.READY || picker.offer != offer ||
            choice.kind != "window" || choice.mirrorFocusable != true) return false
        val payload = expected.mirror?.let { ViewerModes.focusMirrorWindow(it, offer, choice.id) } ?: return false
        val current = mirrorControlFence(expected, stillCurrent) ?: return false
        fun allowed() = current() && windowList?.windowPicker?.let {
            it.supportsMirrorFocus && it.phase == WindowPicker.Phase.READY && it.offer == offer
        } == true
        return allowed() && enqueueSend(Kind.GESTURE, payload, ::allowed)
    }

    fun sendViewerMirrorGesture(expected: ViewerModes.State, gesture: String, stillCurrent: () -> Boolean): Boolean {
        if (gesture !in setOf("swipeRight", "swipeLeft", "swipeUp")) return false
        val scope = expected.mirror?.controlScope ?: return false
        val current = mirrorControlFence(expected, stillCurrent) ?: return false
        val payload = Json.bytes(WindowPicker.scopedPayload(mapOf("gesture" to gesture), scope))
        return current() && enqueueSend(Kind.GESTURE, payload, current)
    }

    /** Exact Space selection is a controlled Mirror gesture on the advertised display. */
    fun selectViewerMirrorSpace(expected: ViewerModes.State, id: String, stillCurrent: () -> Boolean): Boolean {
        val payload = expected.mirror?.let { ViewerModes.selectSpace(it, id) } ?: return false
        val current = mirrorControlFence(expected, stillCurrent) ?: return false
        return current() && enqueueSend(Kind.GESTURE, payload, current)
    }

    fun selectViewerMirrorWorkspace(expected: ViewerModes.State, display: String, id: String,
                                    revision: String, stillCurrent: () -> Boolean): Boolean {
        val payload = expected.mirror?.let { ViewerModes.selectWorkspace(it, display, id, revision) } ?: return false
        val current = mirrorControlFence(expected, stillCurrent) ?: return false
        return current() && enqueueSend(Kind.GESTURE, payload, current)
    }

    /** The one recovery gesture offered during a paused control grant. */
    fun closeViewerMirrorOverview(expected: ViewerModes.State, stillCurrent: () -> Boolean): Boolean {
        val scope = expected.mirror?.controlScope ?: return false
        val current = mirrorControlFence(expected, stillCurrent, requiresPaused = true) ?: return false
        val payload = WindowPicker.scopedPayload(mapOf("gesture" to "closeSpaceOverview"), scope)
        return current() && enqueueSend(Kind.GESTURE, Json.bytes(payload), current)
    }

    private fun mirrorControlFence(
        expected: ViewerModes.State, stillCurrent: () -> Boolean, requiresPaused: Boolean = false,
    ): (() -> Boolean)? {
        if (expected.mirror?.canControl != true || expected.mirror.controlScope == null ||
            expected.mirror.inputPaused != requiresPaused) return null
        val epoch = viewerModeEpoch.get()
        val launch = windowList?.launchID
        return {
            val list = windowList
            viewerModeEpoch.get() == epoch && admitsViewerMirrorControl(list) && list?.launchID == launch &&
                list?.viewerModes == expected && stillCurrent() && viewerModeEpoch.get() == epoch
        }
    }

    private fun admitsPictureMedia(): Boolean {
        if (ended.get() || closingWithGoodbye || goodbye != null) return false
        val list = windowList ?: return true
        if (list.scopedWindow != true) return true
        return list.active is Source.Window || admitsViewerMirror(list)
    }

    /** The viewer can lose foreground focus before the activity's background hold begins. */
    fun setViewerModeForeground(foreground: Boolean) {
        synchronized(viewerModeLock) {
            if (viewerModeForeground == foreground) return
            viewerModeForeground = foreground
            if (!foreground) {
                viewerModeEpoch.incrementAndGet()
                stopBackgroundMirrorControl(windowList)
            }
        }
    }

    /** A paused viewer can only retire the named grant, including an acknowledgement racing pause. */
    private fun stopBackgroundMirrorControl(list: WindowList?) {
        val state = list?.viewerModes ?: return
        val mirror = state.mirror ?: return
        val scope = mirror.controlScope ?: return
        val allowed = {
            val current = windowList
            val currentMode = current?.viewerModes
            viewerModesCurrent(current, requireForeground = false) && current?.launchID == list.launchID &&
                current?.scopedWindow == true && current.active == Source.Desktop && currentMode?.active == "mirror" &&
                currentMode.generation == state.generation && currentMode.mirror?.display == mirror.display &&
                currentMode.mirror.controlScope == scope
        }
        if (!allowed()) return
        val request = ViewerModes.request(state.generation, "mirror", display = mirror.display, control = false) ?: return
        if (mirror.automaticControl) retiredAutomaticMirrorScope = scope
        enqueueSend(Kind.VIEWER_MODE, request, allowed)
    }

    /** Ask for a fresh picture on the same live source, including a window that has gone still. */
    fun requestKeyframe(stillNeeded: () -> Boolean) {
        val picture = windowList ?: return
        if (picture.active == Source.None || picture.locked == true) return
        send(Kind.KEYFRAME_REQUEST) {
            val live = windowList
            !ended.get() && live != null && live.active == picture.active && live.launchID == picture.launchID &&
                live.locked != true && stillNeeded()
        }
    }

    /**
     * Writes [payload] with [timestamp] as the header time, and returns only after that write
     * has finished or the session has ended. Kind 48 packets use the capture time of the first
     * sample. The caller releases its send window from this return, so the window counts bytes
     * that actually went out. [send] stays asynchronous and stamps [Wire.now].
     */
    fun sendAt(kind: Int, payload: ByteArray, timestamp: Double, stillAllowed: () -> Boolean = { true }): Boolean {
        if (ended.get()) return false
        val bytes = Wire.encode(kind, payload, timestamp = timestamp)
        val done = CountDownLatch(1)
        val wrote = AtomicBoolean(false)
        try {
            writer.execute {
                try {
                    val sink = out
                    if (sink != null && !ended.get() && stillAllowed()) {
                        sink.write(bytes)
                        sink.flush()
                        wrote.set(true)
                    }
                } catch (e: IOException) {
                    end(null, e)
                } finally {
                    done.countDown()
                }
            }
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            return false
        }
        try {
            done.await()
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
        }
        return wrote.get()
    }

    fun select(source: Source) {
        if (!HostScope.wholeHost(windowList)) return
        if (source != Source.None) lastPick = System.currentTimeMillis()
        sendJson(Kind.SELECT_SOURCE, source.toJson())
    }

    fun selectScopedWindow(expected: WindowList, id: Long): Boolean {
        val list = windowList ?: return false
        if (!paired || ended.get() || expected.scopedWindowSwitch != list.scopedWindowSwitch) return false
        val payload = WindowPicker.scopedSelection(list, id) ?: return false
        send(Kind.SELECT_SOURCE, Json.bytes(payload)) { windowList?.scopedWindowSwitch == list.scopedWindowSwitch }
        return true
    }

    fun setSiblingWindowPreviews(expected: WindowList, enabled: Boolean) {
        val scope = expected.scopedWindowSwitch ?: return
        send(Kind.SESSION_THUMBNAIL_PREFERENCE, Json.bytes(mapOf("scope" to scope, "enabled" to enabled))) {
            val list = windowList
            !ended.get() && goodbye == null && !backgroundPaused &&
                SessionThumbnails.scope(list, paired, foreground = true) == scope &&
                list?.siblingWindowPreviews != null
        }
    }

    private fun pictureInputCurrent(scope: String?): Boolean =
        windowList?.scopedWindowSwitch == scope && (scope == null || scopedPictureScope == scope)

    fun sessionCheckScope(): String? {
        val list = windowList ?: return null
        return list.scopedWindowSwitch?.takeIf { paired && !ended.get() && goodbye == null &&
            list.sessionCheck && list.active is Source.Window && list.locked != true }
    }

    fun checkMicrophone(scope: String, request: String) {
        if (sessionCheckScope() != scope) return
        send(Kind.SESSION_CHECK, Json.bytes(mapOf("scope" to scope, "code" to "checkMic", "request" to request))) {
            sessionCheckScope() == scope
        }
    }

    fun input(event: Map<String, Any?>, expectedScope: String? = windowList?.scopedWindowSwitch) {
        if (event["scopedSelectDrag"] == true) {
            dispatchSelectDrag(event)
            return
        }
        if (ScopedDivider.isDrag(event)) {
            dispatchDivider(event)
            return
        }
        val list = windowList ?: return
        if (list.scopedWindowSwitch != expectedScope || !pictureInputCurrent(expectedScope)) return
        if (HostScope.isScoped(list) && (list.locked == true || list.active !is Source.Window)) return
        if (!HostScope.acceptsRemoteInput(list, event)) return
        if (PhoneText.openTerminalComposerOnTap(list) && (event.containsKey("key") || event.containsKey("text"))) {
            sendTerminalInput(list, listOf(event)) { true }
            return
        }
        // A scoped window drops motion and button-down. Older hosts also drop anything but a
        // vertical page. scopedScroll 1 adds continuous steps and their phase brackets.
        if (HostScope.isScoped(list) && !ScopedPointer.exactWindow(event) &&
            !(PictureScroll.offered(list) && PictureScroll.allowed(event))) return
        val scopedEvent = WindowPicker.scopedPayload(event, expectedScope)
        // A scroll queued under one grant must not land on the next window, lock, or field.
        if (PictureScroll.traffic(event)) {
            val queued = PictureScroll.grant(list)
            val bytes = Wire.encode(Kind.INPUT, Json.bytes(scopedEvent))
            try {
                writer.execute {
                    if (ended.get() || PictureScroll.stale(queued, windowList)) return@execute
                    try {
                        out?.write(bytes)
                        out?.flush()
                    } catch (e: IOException) {
                        end(null, e)
                    }
                }
            } catch (_: java.util.concurrent.RejectedExecutionException) {
                // Ended.
            }
            return
        }
        sendJson(Kind.INPUT, scopedEvent)
    }

    /**
     * Kind 219 `set` for [expected]'s slider scope. Dropped unless the latest list still has that scope, window and
     * launch when it is written, so a queued edit cannot reach the next share.
     */
    fun sendScopedSlider(expected: WindowList, message: ScopedSlider): Boolean {
        val scope = ScopedSlider.scope(expected) ?: return false
        if (message.op != ScopedSlider.Op.SET || message.scope != scope || !message.isValid) return false
        fun current(): Boolean {
            val latest = windowList ?: return false
            return !ended.get() && goodbye == null && ScopedSlider.scope(latest) == scope && latest.active == expected.active &&
                latest.launchID == expected.launchID && pictureInputCurrent(expected.scopedWindowSwitch)
        }
        if (!paired || !current()) return false
        val bytes = Wire.encode(Kind.SCOPED_SLIDER, Json.bytes(message.toMap()))
        return try {
            writer.execute {
                if (!current()) return@execute
                try {
                    val sink = out ?: return@execute
                    sink.write(bytes)
                    sink.flush()
                } catch (e: IOException) {
                    end(null, e)
                }
            }
            true
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            false
        }
    }

    /** Exactly one click, fenced to the same window and negotiated host at the writer. */
    fun sendScopedFieldTap(expected: WindowList, x: Double, y: Double, tapId: String): Boolean {
        val scope = ScopedFieldTap.scope(expected) ?: return false
        val epoch = fieldTapEpoch
        val expiresAt = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(ScopedFieldTap.MAX_AGE_MS)
        fun current(): Boolean {
            val latest = windowList ?: return false
            return !ended.get() && fieldTapEpoch == epoch && ScopedFieldTap.scope(latest) == scope && latest.active == expected.active &&
                latest.launchID == expected.launchID && pictureInputCurrent(expected.scopedWindowSwitch) &&
                System.nanoTime() < expiresAt
        }
        if (!paired || !current()) return false
        val event = ScopedPointer.leftUp(x, y, tapId, scope) ?: return false
        val bytes = Wire.encode(Kind.INPUT, Json.bytes(WindowPicker.scopedPayload(event, expected.scopedWindowSwitch)))
        return try {
            writer.execute {
                if (!current()) return@execute
                try {
                    val sink = out ?: return@execute
                    sink.write(bytes)
                    sink.flush()
                } catch (e: IOException) {
                    end(null, e)
                }
            }
            true
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            false
        }
    }

    /**
     * Kind 205 for the divider this session's latest list still grants. The write is dropped
     * when that launch, window, token, or rectangle changed, so a queued stroke cannot land
     * on the next grant. The host clamps the split on its own.
     */
    private fun dispatchDivider(event: Map<String, Any?>) {
        val drag = ScopedDivider.parseDrag(event) ?: return
        val grant = ScopedDivider.grant(windowList) ?: return
        val token = drag["token"] as? String ?: return
        val x = drag["x"] as? Double ?: return
        val y = drag["y"] as? Double ?: return
        if (token != grant.token || !grant.contains(x, y) || ended.get()) return
        val bytes = Wire.encode(Kind.SCOPED_DIVIDER_DRAG, Json.bytes(drag))
        try {
            writer.execute {
                if (ended.get() || ScopedDivider.grant(windowList) != grant) return@execute
                try {
                    out?.write(bytes)
                    out?.flush()
                } catch (e: IOException) {
                    end(null, e)
                }
            }
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            // Ended.
        }
    }

    /**
     * Kind 222 for the publication this session's latest list still names. The write is dropped
     * when that grant changed, so a queued stroke cannot land on the next window.
     */
    private fun dispatchSelectDrag(event: Map<String, Any?>) {
        val grant = event["grant"] as? String ?: return
        val stroke = event["stroke"] as? String ?: return
        if (!ScopedField.validToken(grant) || !ScopedField.validToken(stroke)) return
        val held = when (val raw = event["heldMs"]) {
            is Int -> raw
            is Long -> if (raw in Int.MIN_VALUE.toLong()..Int.MAX_VALUE.toLong()) raw.toInt() else return
            else -> return
        }
        if (held !in 0..ScopedSelectDrag.MAX_HELD_MS) return
        val rawPoints = event["points"] as? List<*> ?: return
        if (rawPoints.size !in 2..ScopedSelectDrag.MAX_POINTS) return
        val points = ArrayList<List<Double>>(rawPoints.size)
        for (item in rawPoints) {
            val pair = item as? List<*> ?: return
            if (pair.size != 2) return
            val x = (pair[0] as? Number)?.toDouble() ?: return
            val y = (pair[1] as? Number)?.toDouble() ?: return
            if (!x.isFinite() || !y.isFinite() || x !in 0.0..<1.0 || y !in 0.0..<1.0) return
            points.add(listOf(x, y))
        }
        if (ScopedSelectDrag.grant(windowList) != grant || ended.get()) return
        val body = linkedMapOf<String, Any?>(
            "grant" to grant,
            "stroke" to stroke,
            "points" to points,
            "heldMs" to held,
        )
        val bytes = Json.bytes(body)
        if (bytes.size > ScopedSelectDrag.MAX_BYTES) return
        enqueueSend(Kind.SCOPED_SELECT_DRAG, bytes) {
            !ended.get() && ScopedSelectDrag.grant(windowList) == grant
        }
    }

    /** Kind 218, only to a paired Mac whose current list advertises its Dock, and only while it still does. */
    fun sendMacDock(payload: ByteArray): Boolean {
        if (!paired || ended.get() || payload.size > MacDock.MAX_REQUEST_BYTES || !MacDock.advertised(windowList)) return false
        val generation = windowList?.viewerModes?.generation
        return enqueueSend(Kind.MAC_DOCK, payload) {
            val live = windowList
            !ended.get() && MacDock.advertised(live) && live?.viewerModes?.generation == generation
        }
    }

    /** Kind 202. Scoped windows use the picker. A negotiated mirror only uses its read-only gallery. */
    fun sendWindowPicker(payload: ByteArray): Boolean {
        val epoch = viewerModeEpoch.get()
        val list = windowList
        val mirrorGallery = admitsViewerMirror(list)
        if (!WindowPicker.canSend(list, mirrorGallery) || ended.get()) return false
        val picker = if (paired) list?.windowPicker else null
        val command = WindowPicker.readCommand(payload, supportsPreviews = picker?.supportsPreviews == true,
            supportsWindowPreviews = picker?.supportsWindowPreviews == true,
            supportsOffscreenPreviews = picker?.supportsOffscreenPreviews == true) ?: return false
        if (!mirrorGallery) {
            return enqueueSend(Kind.WINDOW_PICKER, payload) {
                val live = windowList
                !ended.get() && !(live?.scopedWindow == true && live.active == Source.Desktop)
            }
        }
        if (command == "choose" || picker == null) return false
        val requestedOffer = Json.parseObject(payload)?.str("offer")
        if (requestedOffer != null && requestedOffer != picker.offer) return false
        val generation = list?.viewerModes?.generation
        val launch = list?.launchID
        return enqueueSend(Kind.WINDOW_PICKER, payload) {
            val live = windowList ?: return@enqueueSend false
            val currentPicker = live.windowPicker ?: return@enqueueSend false
            admitsViewerMirror(live) && live.viewerModes?.generation == generation && live.launchID == launch &&
                viewerModeEpoch.get() == epoch && currentPicker.offer == picker.offer
        }
    }

    fun canOpenMacTerminal(): Boolean = supportsMacTerminal && !ended.get() && goodbye == null &&
        !backgroundPaused && MacTerminal.offered(windowList)

    fun canResumeMacTerminal(): Boolean = canOpenMacTerminal() && MacTerminal.resumable(windowList)

    fun canPersistMacTerminal(): Boolean = canOpenMacTerminal() && MacTerminal.persistent(windowList)

    fun openMacTerminal(id: UUID, size: MacTerminal.Size, attachment: MacTerminal.Attachment? = null): Boolean = synchronized(macTerminalLock) {
        if (!canOpenMacTerminal() || macTerminal != null || (attachment != null && !canPersistMacTerminal())) return false
        val request = TerminalRequest(id, canResumeMacTerminal(), attachment)
        macTerminal = request
        val queued = enqueueMacTerminal {
            val send = synchronized(macTerminalLock) {
                (macTerminal === request && canOpenMacTerminal() &&
                    (attachment == null || canPersistMacTerminal())).also { request.openSent = it }
            }
            if (send) writeMacTerminal(if (attachment == null) MacTerminal.open(id, size) else MacTerminal.open(id, size, attachment))
        }
        if (!queued) macTerminal = null
        queued
    }

    fun isMacTerminalCurrent(id: UUID): Boolean = synchronized(macTerminalLock) {
        macTerminal?.id == id && canOpenMacTerminal()
    }

    fun hasMacTerminalExited(id: UUID): Boolean = synchronized(macTerminalLock) {
        val request = macTerminal
        request?.id == id && request.exited
    }

    fun resizeMacTerminal(id: UUID, size: MacTerminal.Size): Boolean =
        sendToMacTerminal(id) { request ->
            if (terminalWriteAllowed(request)) writeMacTerminal(MacTerminal.resize(id, size))
        }

    fun setMacTerminalInputForeground(foreground: Boolean) = synchronized(macTerminalLock) {
        if (macTerminalInputForeground != foreground) {
            macTerminalInputForeground = foreground
            macTerminalInputEpoch++
        }
    }

    fun inputMacTerminal(id: UUID, data: ByteArray): Boolean = synchronized(macTerminalLock) {
        if (data.isEmpty()) return true
        if (data.size > 16 * MacTerminal.MAX_DATA) return false
        if (!macTerminalInputForeground) return false
        val epoch = macTerminalInputEpoch
        sendToMacTerminal(id) { request ->
            var offset = 0
            while (offset < data.size && synchronized(macTerminalLock) {
                macTerminalInputForeground && macTerminalInputEpoch == epoch && terminalWriteAllowed(request)
            }) {
                val limit = minOf(data.size, offset + MacTerminal.MAX_DATA)
                writeMacTerminal(MacTerminal.input(id, data.copyOfRange(offset, limit)))
                offset = limit
            }
        }
    }

    fun closeMacTerminal(id: UUID) = synchronized(macTerminalLock) {
        if (macTerminal?.id == id) revokeMacTerminal()
    }

    fun endMacTerminal(id: UUID): Boolean = synchronized(macTerminalLock) {
        val request = macTerminal ?: return false
        if (request.id != id || !request.opened || request.exited || !canOpenMacTerminal()) return false
        revokeMacTerminal(end = true)
    }

    private fun terminalWriteAllowed(request: TerminalRequest) = synchronized(macTerminalLock) {
        macTerminal === request && request.opened && !request.exited && canOpenMacTerminal()
    }

    private fun sendToMacTerminal(id: UUID, action: (TerminalRequest) -> Unit): Boolean = synchronized(macTerminalLock) {
        val request = macTerminal ?: return false
        if (request.id != id || request.exited || !request.opened || !canOpenMacTerminal() ||
            !macTerminalWrites.tryAcquire()) return false
        val queued = enqueueMacTerminal {
            try { action(request) } finally { macTerminalWrites.release() }
        }
        if (!queued) macTerminalWrites.release()
        queued
    }

    // Called under macTerminalLock. Queue the retirement before any later Open on this writer.
    private fun revokeMacTerminal(sendClose: Boolean = true, end: Boolean = false): Boolean {
        val request = macTerminal ?: return false
        macTerminal = null
        if (!sendClose || !request.openSent || request.exited) return false
        val command = if (request.resumable && !end) MacTerminal.detach(request.id) else MacTerminal.close(request.id)
        return enqueueMacTerminal { writeMacTerminal(command) }
    }

    private fun enqueueMacTerminal(action: () -> Unit): Boolean = try {
        writer.execute {
            try { action() } catch (e: IOException) { end(null, e) }
        }
        true
    } catch (_: java.util.concurrent.RejectedExecutionException) {
        false
    }

    private fun writeMacTerminal(payload: ByteArray) {
        if (ended.get()) return
        out?.write(Wire.encode(Kind.MAC_TERMINAL, payload))
        out?.flush()
    }

    private fun receiveMacTerminal(payload: ByteArray) {
        if (!canOpenMacTerminal()) return
        val event = MacTerminal.readEvent(payload) ?: return
        val deliver = synchronized(macTerminalLock) {
            val request = macTerminal ?: return
            if (request.id != event.id || !request.openSent || request.exited || !canOpenMacTerminal()) return
            when (event) {
                is MacTerminal.Event.Opened -> if (request.opened) false else {
                    request.opened = true
                    true
                }
                is MacTerminal.Event.Output -> request.opened || request.resumable
                is MacTerminal.Event.Ended -> {
                    if (event.reason == MacTerminal.EndReason.MISSING &&
                        (request.attachment?.reattach != true || request.opened)) return
                    request.exited = true
                    true
                }
            }
        }
        if (deliver) listener.onMacTerminal(event)
    }

    /** Kind 209 device → host control message (accept, ack, complete, cancel) on a paired session. */
    fun sendFileTransfer(payload: ByteArray, stillAllowed: () -> Boolean = { true }): Boolean {
        if (!paired || ended.get() || payload.isEmpty() || payload.size > FileTransfer.MAX_DEVICE_PAYLOAD) return false
        if (!stillAllowed()) return false
        val bytes = Wire.encode(Kind.FILE_TRANSFER, payload)
        return try {
            writer.execute {
                if (ended.get() || !stillAllowed()) return@execute
                try {
                    out?.write(bytes)
                    out?.flush()
                } catch (e: IOException) {
                    end(null, e)
                }
            }
            true
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            false
        }
    }

    /**
     * Kind 206 device operations require the current pinned offer. A display OPEN admits bounded
     * input writes until its token or display grant changes, or its CLOSE is enqueued.
     */
    fun sendScreenSignIn(payload: ByteArray, acceptedPicture: Boolean = false): ScreenSignIn.WriteResult {
        val frame = ScreenSignIn.parse(payload) ?: return ScreenSignIn.WriteResult.STALE_SCOPE
        if (frame.op == ScreenSignIn.RELEASE || frame.op == ScreenSignIn.RENEW) {
            return enqueueSignInHandoff(frame, payload)
        }
        if (frame.op != ScreenSignIn.OPEN && frame.op != ScreenSignIn.DATA &&
            frame.op != ScreenSignIn.CLOSE && frame.op != ScreenSignIn.ACK) return ScreenSignIn.WriteResult.STALE_SCOPE
        return enqueueScreenSignIn(frame, payload, pictureAck = acceptedPicture && frame.op == ScreenSignIn.ACK)
    }

    /** Takes both parts of a click or keypress in one writer job. The callback runs after flush. */
    fun sendScreenSignInInput(pair: List<ByteArray>, written: (Boolean) -> Unit): ScreenSignIn.WriteResult {
        if (pair.size != 2) return ScreenSignIn.WriteResult.STALE_SCOPE
        val down = ScreenSignIn.parse(pair[0]) ?: return ScreenSignIn.WriteResult.STALE_SCOPE
        val up = ScreenSignIn.parse(pair[1]) ?: return ScreenSignIn.WriteResult.STALE_SCOPE
        if (down.op != ScreenSignIn.INTERACTION || up.op != ScreenSignIn.INTERACTION || down.token != up.token ||
            !ScreenSignIn.validInteractionPair(down.data, up.data)) return ScreenSignIn.WriteResult.STALE_SCOPE
        return enqueueScreenSignIn(down, pair[0], pair[1], written)
    }

    private fun enqueueScreenSignIn(
        frame: ScreenSignIn.Frame,
        payload: ByteArray,
        release: ByteArray? = null,
        written: ((Boolean) -> Unit)? = null,
        pictureAck: Boolean = false,
    ): ScreenSignIn.WriteResult {
        if (frame.op == ScreenSignIn.CLOSE) revokeSignInInput(frame.token)
        if (target.pin == null || target.plain || ended.get()) return ScreenSignIn.WriteResult.STALE_SCOPE
        val input = release != null
        val opensDisplay = frame.op == ScreenSignIn.OPEN && frame.data.isNotEmpty()
        val opensHandoff = opensDisplay && frame.data[0].toInt() == ScreenSignIn.OPEN_HANDOFF
        val display = input || opensDisplay || pictureAck
        val list = windowList
        val grant = SignInGrant(frame.token, list?.launchID)
        if (!matchesSignInGrant(list, grant, display)) return ScreenSignIn.WriteResult.STALE_SCOPE
        if (opensHandoff && !ScreenSignIn.allowsHandoff(list)) return ScreenSignIn.WriteResult.STALE_SCOPE
        if (input && interactiveSignInGrant.get() != grant) return ScreenSignIn.WriteResult.STALE_SCOPE
        if (input && !signInInteractions.tryAcquire(2)) return ScreenSignIn.WriteResult.WRITER_CAPACITY
        if (opensDisplay) {
            if (!interactiveSignInGrant.compareAndSet(null, grant)) return ScreenSignIn.WriteResult.STALE_SCOPE
            if (!matchesSignInGrant(windowList, grant, display)) {
                interactiveSignInGrant.compareAndSet(grant, null)
                return ScreenSignIn.WriteResult.STALE_SCOPE
            }
        }
        val handoff = if (opensHandoff) synchronized(signInHandoffLock) {
            if (signInHandoff != null) {
                interactiveSignInGrant.compareAndSet(grant, null)
                return ScreenSignIn.WriteResult.STALE_SCOPE
            }
            SignInHandoff(grant).also { signInHandoff = it }
        } else synchronized(signInHandoffLock) { signInHandoff?.takeIf { it.grant == grant } }
        val bytes = Wire.encode(Kind.SCREEN_SIGN_IN, payload)
        val output = if (release == null) bytes else bytes + Wire.encode(Kind.SCREEN_SIGN_IN, release)
        return try {
            writer.execute {
                var flushed = false
                try {
                    if (ended.get() || !matchesSignInGrant(windowList, grant, display)) return@execute
                    if (display && interactiveSignInGrant.get() != grant) return@execute
                    if (opensHandoff && !ScreenSignIn.allowsHandoff(windowList)) return@execute
                    val socketOutput = out ?: return@execute
                    if (handoff != null && !synchronized(signInHandoffLock) {
                            if (signInHandoff !== handoff || handoff.received || handoff.revoked) false
                            else {
                                // A host reply can arrive as soon as these bytes enter the socket.
                                if (pictureAck) handoff.pictureAcknowledged = true
                                true
                            }
                        }) return@execute
                    socketOutput.write(output)
                    socketOutput.flush()
                    flushed = true
                } catch (e: IOException) {
                    end(null, e)
                } finally {
                    if (opensDisplay && !flushed) interactiveSignInGrant.compareAndSet(grant, null)
                    if (opensHandoff && handoff != null && !flushed) forgetSignInHandoff(handoff)
                    if (input) signInInteractions.release(2)
                    written?.invoke(flushed)
                }
            }
            ScreenSignIn.WriteResult.QUEUED
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            if (input) signInInteractions.release(2)
            if (opensDisplay) interactiveSignInGrant.compareAndSet(grant, null)
            if (opensHandoff && handoff != null) forgetSignInHandoff(handoff)
            if (ended.get()) ScreenSignIn.WriteResult.STALE_SCOPE else ScreenSignIn.WriteResult.WRITER_CAPACITY
        }
    }

    private fun matchesSignInGrant(list: WindowList?, grant: SignInGrant, display: Boolean): Boolean =
        list?.launchID == grant.launchID && ScreenSignIn.offer(list, paired = true, live = true) == grant.token &&
            (!display || ScreenSignIn.allowsDisplay(list))

    private fun revokeSignInInput(token: String) {
        interactiveSignInGrant.updateAndGet { current -> current?.takeUnless { it.token == token } }
    }

    /** Outside the lock offer, this exact connection only has authority to renew or release. */
    private fun enqueueSignInHandoff(frame: ScreenSignIn.Frame, payload: ByteArray): ScreenSignIn.WriteResult {
        if (target.pin == null || target.plain || ended.get()) return ScreenSignIn.WriteResult.STALE_SCOPE
        val releasing = frame.op == ScreenSignIn.RELEASE
        val handoff = synchronized(signInHandoffLock) {
            val current = signInHandoff ?: return ScreenSignIn.WriteResult.STALE_SCOPE
            if (current.grant.token != frame.token) return ScreenSignIn.WriteResult.STALE_SCOPE
            if (releasing) {
                // Fence queued renewals and any outstanding portal input before queuing RELEASE.
                signInHandoff = null
                revokeSignInInput(frame.token)
            } else if (!canRenewSignInHandoff(current)) {
                return ScreenSignIn.WriteResult.STALE_SCOPE
            }
            current
        }
        val bytes = Wire.encode(Kind.SCREEN_SIGN_IN, payload)
        return try {
            writer.execute {
                if (ended.get()) return@execute
                if (!releasing && !synchronized(signInHandoffLock) {
                        signInHandoff === handoff && canRenewSignInHandoff(handoff)
                    }) return@execute
                try {
                    val socketOutput = out ?: return@execute
                    socketOutput.write(bytes)
                    socketOutput.flush()
                } catch (e: IOException) {
                    end(null, e)
                }
            }
            ScreenSignIn.WriteResult.QUEUED
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            if (ended.get()) ScreenSignIn.WriteResult.STALE_SCOPE else ScreenSignIn.WriteResult.WRITER_CAPACITY
        }
    }

    private fun canRenewSignInHandoff(handoff: SignInHandoff): Boolean =
        goodbye == null && handoff.received && handoff.pictureAcknowledged && !handoff.revoked &&
            ScreenSignIn.matchesHandoffScope(windowList, handoff.grant.launchID, handoff.grant.token, handoff.unlocked)

    private fun forgetSignInHandoff(handoff: SignInHandoff) = synchronized(signInHandoffLock) {
        if (signInHandoff === handoff) signInHandoff = null
    }

    private fun observeScreenSignIn(frame: ScreenSignIn.Frame) {
        when (frame.op) {
            ScreenSignIn.HANDOFF, ScreenSignIn.CLOSE, ScreenSignIn.ERROR -> {
                revokeSignInInput(frame.token)
                synchronized(signInHandoffLock) {
                    val handoff = signInHandoff ?: return
                    if (handoff.grant.token != frame.token) return
                    if (frame.op == ScreenSignIn.HANDOFF) handoff.received = true else signInHandoff = null
                }
            }
        }
    }

    /**
     * Kind 201 `{token, text}` for the field this session's latest list still grants.
     * The write is dropped if that grant changed before the bytes go out. Returns false when
     * nothing was queued. Does not send Return and does not retry.
     */
    fun sendScopedField(payload: ByteArray, stillAllowed: () -> Boolean, onUnsent: () -> Unit): Boolean {
        val edit = ScopedField.parseRequest(payload) ?: return false
        val list = windowList ?: return false
        val grant = HostScope.fieldGrant(list) ?: return false
        if (!paired || grant.token != edit.first || ended.get() || !stillAllowed()) return false
        val windowId = grant.windowId
        val bytes = Wire.encode(Kind.SCOPED_FIELD_EDIT, payload)
        return try {
            writer.execute {
                if (ended.get()) return@execute
                val latest = windowList
                val still = HostScope.fieldGrant(latest)
                if (still?.token != edit.first || still.windowId != windowId || latest?.launchID != list.launchID) return@execute
                if (!stillAllowed()) return@execute onUnsent()
                try {
                    out?.write(bytes)
                    out?.flush()
                } catch (e: IOException) {
                    end(null, e)
                }
            }
            true
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            false
        }
    }

    fun sendInlineField(edit: InlineField.Edit, stillAllowed: () -> Boolean, onUnsent: () -> Unit): Boolean {
        val list = windowList
        val window = list?.active as? Source.Window ?: return false
        val grant = HostScope.inlineGrant(list) ?: return false
        val backspace = edit.backspace
        if (backspace != null && (!paired ||
                grant.backspace != InlineField.BACKSPACE_GENERATION || backspace !in 1..InlineField.MAX_BACKSPACE)) return false
        val submit = edit.submit == true
        if (submit && (!paired || grant.submit != InlineField.SUBMIT_GENERATION || grant.multiline)) return false
        if (ended.get() || !stillAllowed() || grant.token != edit.token || grant.revision > edit.revision ||
            edit.revision !in 0 until Long.MAX_VALUE || !InlineField.validText(edit.text)) return false
        val bytes = Wire.encode(Kind.INLINE_FIELD_EDIT, edit.wire())
        return try {
            writer.execute {
                val latest = windowList
                val still = HostScope.inlineGrant(latest)
                // The list can lag the applied ack. It may never be ahead of this request.
                if (ended.get() || latest?.active != window || latest.launchID != list.launchID ||
                    still == null || still.token != grant.token || still.revision > edit.revision ||
                    (backspace != null && still.backspace != InlineField.BACKSPACE_GENERATION) ||
                    (submit && (still.submit != InlineField.SUBMIT_GENERATION || still.multiline))) return@execute
                if (!stillAllowed()) return@execute onUnsent()
                try {
                    out?.write(bytes)
                    out?.flush()
                } catch (e: IOException) {
                    end(null, e)
                }
            }
            true
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            false
        }
    }

    /** Delivers an IME commit only while the exact editor and picture are current. */
    fun sendScopedFieldInput(hint: ScopedFieldFocus, manual: Boolean, events: List<Map<String, Any?>>,
                             stillAllowed: () -> Boolean): Boolean {
        fun current() = paired && !ended.get() && !backgroundPaused && scopedFieldFocus == hint &&
            ScopedFieldFocus.scope(windowList) == hint.scope && pictureInputCurrent(hint.scope) && stillAllowed()
        if (events.isEmpty() || !current()) return false
        val frames = events.map { Wire.encode(Kind.INPUT, Json.bytes(hint.encodeInput(it, manual) ?: return false)) }
        return try {
            writer.execute {
                if (!current()) return@execute
                try {
                    val sink = out ?: return@execute
                    frames.forEach { sink.write(it) }
                    sink.flush()
                } catch (e: IOException) {
                    end(null, e)
                }
            }
            true
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            false
        }
    }

    /** Writes one terminal IME operation in order, only while its input and window grants live. */
    fun sendTerminalInput(expected: WindowList, events: List<Map<String, Any?>>, stillAllowed: () -> Boolean): Boolean {
        val epoch = terminalGrantEpoch
        val extrasEpoch = terminalExtrasEpoch
        val requiresExtras = events.any { it.containsKey("terminalShortcut") || TerminalShortcut.isExtraControlKey(it) }
        fun current(): Boolean {
            val live = windowList ?: return false
            return !ended.get() && terminalGrantEpoch == epoch && live.active == expected.active &&
                live.launchID == expected.launchID && pictureInputCurrent(expected.scopedWindowSwitch) &&
                PhoneText.openTerminalComposerOnTap(live) &&
                (!requiresExtras || terminalExtrasEpoch == extrasEpoch) &&
                events.all { HostScope.acceptsRemoteInput(live, it) } && stillAllowed()
        }
        if (!paired || !PhoneText.openTerminalComposerOnTap(expected) || events.isEmpty() ||
            !events.all { HostScope.acceptsRemoteInput(expected, it) } || !current()) return false
        val frames = events.map {
            Wire.encode(Kind.INPUT, Json.bytes(WindowPicker.scopedPayload(it, expected.scopedWindowSwitch)))
        }
        return try {
            writer.execute {
                if (!current()) return@execute
                try {
                    val sink = out ?: return@execute
                    frames.forEach { sink.write(it) }
                    sink.flush()
                } catch (e: IOException) {
                    end(null, e)
                }
            }
            true
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            false
        }
    }

    fun listenForScopedAudio(grant: String, subscription: String, enabled: Boolean, stillEnabled: () -> Boolean = { true }): Boolean {
        if (!canListenForAudio || ended.get() || !ScopedField.validToken(grant) || !ScopedField.validToken(subscription)) return false
        fun scope(): AudioPlaybackWire.ScopedGrant? {
            if (closingWithGoodbye || goodbye != null || backgroundPaused) return null
            val list = windowList
            return AudioPlaybackWire.scopedGrant(list, admitsViewerMirror(list))
        }
        val expected = if (enabled) scope()?.takeIf { it.token == grant } ?: return false else null
        val payload = mapOf("grant" to grant, "listen" to enabled, "subscription" to subscription)
        return enqueueSend(Kind.SCOPED_AUDIO_LISTEN, Json.bytes(payload)) {
            !ended.get() && (!enabled || (scope() == expected && stillEnabled()))
        }
    }

    fun viewport(v: Map<String, Any?>) = sendJson(Kind.VIEWPORT, v)

    fun launchApp(bundleID: String) {
        if (!HostScope.wholeHost(windowList)) return
        lastPick = System.currentTimeMillis()
        sendJson(Kind.LAUNCH_APP, Payloads.launchApp(bundleID))
    }

    fun windowCommand(id: Long, action: String) {
        if (!HostScope.wholeHost(windowList)) return
        sendJson(Kind.WINDOW_COMMAND, Payloads.windowCommand(id, action))
    }

    fun close() = end(null, null)

    /** Best-effort lifecycle signal (e.g. "background" / "foreground") without closing the socket. */
    fun sendGoodbye(reason: String) {
        if (ended.get()) return
        sendJson(Kind.GOODBYE, mapOf("reason" to reason))
    }

    /** Pause liveness timeout while backgrounded so OS cgroup freezing cannot suicide a live socket on return. */
    fun setBackgroundPaused(paused: Boolean) {
        synchronized(macTerminalLock) {
            backgroundPaused = paused
            if (paused) {
                viewerModeEpoch.incrementAndGet()
                revokeMacTerminal()
            }
        }
        if (!paused) lastReceived = System.nanoTime()
    }

    /** Best-effort explicit disconnect notice so the Mac ends any background hold immediately. */
    fun closeWithGoodbye(reason: String) {
        closingWithGoodbye = true
        if (!ended.get()) {
            val bytes = Wire.encode(Kind.GOODBYE, Json.bytes(mapOf("reason" to reason)))
            try {
                writer.submit {
                    try {
                        out?.write(bytes)
                        out?.flush()
                        // Half-close write side first so the OS sends a clean FIN after the goodbye
                        // packet rather than a TCP RST (which would discard unread video frames and
                        // drop our goodbye packet in flight).
                        try { socket?.shutdownOutput() } catch (_: Exception) {}
                        Thread.sleep(150)
                    } catch (_: Exception) {}
                }.get(400, TimeUnit.MILLISECONDS)
            } catch (_: Exception) {}
        }
        end(null, null)
    }

    val isEnded get() = ended.get()

    // --- Receiving ---

    private fun readLoop() {
        try {
            val s = socket ?: return
            val reader = MessageReader(s.getInputStream()) { count ->
                val now = System.nanoTime()
                lastReceived = now
                synchronized(creditLock) {
                    if (!creditClockOffset.isNaN()) {
                        creditOffset += count
                        if (creditHasPicture && now - creditLastBytesAt > 2_000_000_000) {
                            creditRecoveryFloor = now / 1e9 - 1
                        }
                        creditLastBytesAt = now
                        sendViewerCredit(now)
                    }
                }
            }
            while (!ended.get()) {
                val m = reader.next() ?: break
                handle(m)
            }
            end(goodbye, if (goodbye == null && !ended.get()) IOException("The Mac closed the connection.") else null)
        } catch (e: Exception) {
            end(goodbye, if (goodbye != null) null else e)
        }
    }

    // The reader owns the offset and clock samples. The timers flush the latest offset under this lock.
    private val creditLock = Any()
    private val creditAckIntervalNanos = TimeUnit.MILLISECONDS.toNanos(25)
    private var creditOffset = 0L
    private var creditSent = 0L
    private var creditLastAck = 0L
    private var creditFlushScheduled = false
    private var creditClockOffset = Double.NaN
    private var creditHasPicture = false
    private var creditLastBytesAt = 0L
    private var creditRecoveryFloor: Double? = null
    private var creditWaitingSince: Long? = null
    private var creditLastKeyframeRequest: Long? = null

    private fun sendViewerCredit(now: Long, force: Boolean = false) {
        if (ended.get()) return
        if (!force) {
            if (creditOffset == creditSent) return
            val remaining = creditAckIntervalNanos - (now - creditLastAck)
            if (remaining > 0) {
                if (!creditFlushScheduled && !backgroundPaused) {
                    try {
                        // A burst can end here with its ACK suppressed. Flush at the next
                        // allowed instant so the sender doesn't have to wait for the ping.
                        timers.schedule({
                            synchronized(creditLock) {
                                creditFlushScheduled = false
                                if (!backgroundPaused) sendViewerCredit(System.nanoTime())
                            }
                        }, remaining, TimeUnit.NANOSECONDS)
                        creditFlushScheduled = true
                    } catch (_: java.util.concurrent.RejectedExecutionException) {
                        // The session is ending.
                    }
                }
                return
            }
        }
        creditSent = creditOffset
        creditLastAck = now
        send(Kind.VIEWER_CREDIT, ByteBuffer.allocate(8).putLong(creditSent).array()) { !ended.get() }
    }

    private fun admitByViewerCredit(m: Message): Boolean = synchronized(creditLock) {
        val now = System.nanoTime()
        val seconds = now / 1e9
        if (m.kind == Kind.VIEWER_CREDIT && m.payload.isEmpty() && paired &&
            creditClockOffset.isNaN() && m.timestamp.isFinite()) {
            creditClockOffset = seconds - m.timestamp
            creditLastBytesAt = now
            sendViewerCredit(now, force = true)
            return@synchronized false
        }
        if (creditClockOffset.isNaN()) return@synchronized true
        if (m.kind == Kind.PONG && m.payload.size == 8 && m.timestamp.isFinite()) {
            val sent = ByteBuffer.wrap(m.payload).double
            val upper = seconds - m.timestamp
            if (sent.isFinite() && sent <= seconds) {
                creditClockOffset = if (sent - m.timestamp > creditClockOffset) upper else minOf(creditClockOffset, upper)
            }
        }
        sendViewerCredit(now, force = m.kind == Kind.FRAME && m.isKeyframe)
        if (m.kind != Kind.FRAME) return@synchronized true
        val encodedAt = m.timestamp + creditClockOffset
        val stale = seconds - encodedAt > 1
        val afterGap = creditRecoveryFloor?.let { encodedAt >= it } ?: true
        if (m.isKeyframe && afterGap && (!creditHasPicture || creditWaitingSince != null || !stale)) {
            creditHasPicture = true
            creditWaitingSince = null
            creditRecoveryFloor = null
            return@synchronized true
        }
        if (!creditHasPicture || stale || !afterGap) {
            if (creditWaitingSince == null) creditWaitingSince = now
        }
        if (creditWaitingSince == null) creditRecoveryFloor = null
        creditWaitingSince == null
    }

    /** The reader-side offer can change before the activity handles the next list on its UI thread. */
    val pickerPreviewOffer: String?
        get() {
            val list = windowList
            if (!paired || ended.get() || goodbye != null || backgroundPaused ||
                !WindowPicker.canSend(list, mirrorGallery = admitsViewerMirror(list))) return null
            val picker = list?.windowPicker ?: return null
            return picker.offer?.takeIf {
                picker.supportsPreviews && !picker.installedCatalog && picker.phase == WindowPicker.Phase.READY
            }
        }

    /** Kind 213. Dropped unless it names a window on the current paired, unlocked, foreground list. */
    private fun deliverSessionThumbnail(payload: ByteArray) {
        if (!paired || ended.get() || goodbye != null || backgroundPaused) return
        val shot = SessionThumbnails.parse(payload) ?: return
        if (!SessionThumbnails.admits(shot, windowList, paired = true, foreground = true)) return
        listener.onSessionThumbnail(shot)
    }

    private fun handle(m: Message) {
        if (!admitByViewerCredit(m)) return
        when (m.kind) {
            Kind.FRAME -> {
                if (!admitsPictureMedia()) return
                synchronized(statsLock) {
                    framesThisSecond++
                    val age = ((Wire.now() - m.timestamp) * 1000).toInt()
                    if (age in 0..60_000) frameAges.add(age)
                }
                listener.onFrame(m.payload, m.isKeyframe, m.timestamp)
                if (m.isKeyframe) {
                    val previousScope = scopedPictureScope
                    scopedPictureScope = windowList?.scopedWindowSwitch
                    if (previousScope != scopedPictureScope) {
                        scopedFieldFocusForPicture()?.let(listener::onScopedFieldFocus)
                    }
                }
            }
            Kind.PARAMETER_SETS -> if (admitsPictureMedia()) {
                ParameterSets.decode(m.payload)?.let(listener::onParameterSets)
            }
            Kind.WINDOW_LIST -> {
                val list = WindowList.parse(m.payload)
                val inline = list?.inlineField
                if (list != null) {
                    onWindowList(if (!paired && inline != null && (inline.backspace != null || inline.literalInput != null)) {
                        list.copy(inlineField = inline.copy(backspace = null, replaces = null, literalInput = null))
                    } else list)
                } else listener.onAudioFence()
            }
            Kind.THUMBNAIL -> ImageBlob.thumbnail(m.payload)?.let { listener.onThumbnail(it.first, it.second) }
            Kind.SESSION_THUMBNAIL -> deliverSessionThumbnail(m.payload)
            Kind.PICKER_PREVIEW -> {
                val offer = pickerPreviewOffer ?: return
                val shot = PickerPreviews.parse(m.payload) ?: return
                if (offer == shot.offer) listener.onPickerPreview(shot)
            }
            Kind.MAC_DOCK -> if (paired && MacDock.advertised(windowList)) {
                MacDock.parse(m.payload)?.let { listener.onMacDock(it) }
            }
            Kind.APP_ICON -> ImageBlob.icon(m.payload)?.let { listener.onAppIcon(it.first, it.second) }
            Kind.APP_LIST -> {
                val list = try { Json.parse(m.payload) as? List<*> } catch (_: Json.ParseError) { null }
                list?.let { l ->
                    listener.onAppList(l.mapNotNull { e ->
                        @Suppress("UNCHECKED_CAST") val a = e as? Map<String, Any?> ?: return@mapNotNull null
                        AppInfo(a.str("name") ?: return@mapNotNull null, a.str("bundleID") ?: return@mapNotNull null)
                    })
                }
            }
            Kind.PONG -> {
                if (m.payload.size == 8) {
                    val sent = ByteBuffer.wrap(m.payload).double
                    val rtt = ((System.nanoTime() / 1e9 - sent) * 1000).toInt()
                    if (rtt in 0..60_000) synchronized(statsLock) { rtts.add(rtt); rttMs = rtt }
                }
                listener.onPong(m.payload)
            }
            Kind.SESSION_CHECK -> {
                val status = SessionCheck.parse(m.payload)
                if (status != null && sessionCheckScope() == status.scope &&
                    (status.inputNotice == null || pictureInputCurrent(status.scope))) {
                    listener.onSessionCheck(status)
                }
            }
            Kind.HOST_SETTINGS -> Json.parseObject(m.payload)?.let { listener.onHostSettings(it) }
            Kind.GOODBYE -> {
                goodbye = Goodbye.parse(m.payload) ?: Goodbye("unknown", null, null, false)
                listener.onAudioFence()
            }
            Kind.AUDIO -> if (canListenForAudio && goodbye == null) listener.onAudio(m.payload)
            Kind.CLIPBOARD -> listener.onClipboard(m.payload)
            Kind.MAC_MENU -> listener.onMacMenu(m.payload)
            Kind.SCOPED_FIELD_EDIT -> listener.onScopedFieldEdit(m.payload)
            Kind.INLINE_FIELD_EDIT -> InlineField.parseAck(m.payload)?.let(listener::onInlineFieldEdit)
            Kind.SCOPED_FIELD_FOCUS -> {
                val hint = ScopedFieldFocus.parse(m.payload)
                val windowScope = ScopedFieldFocus.scope(windowList)
                val expected = windowScope ?: ScopedFieldFocus.mirrorControlScope(windowList)
                if (paired && hint != null && hint.follows(scopedFieldFocus, expected)) {
                    scopedFieldFocus = hint
                    if (windowScope != null) {
                        if (pictureInputCurrent(hint.scope)) listener.onScopedFieldFocus(hint)
                    } else listener.onScopedFieldFocus(hint)
                }
            }
            Kind.SCOPED_SLIDER -> {
                val message = ScopedSlider.parse(m.payload)
                val list = windowList
                if (paired && goodbye == null && message != null && message.op != ScopedSlider.Op.SET &&
                    message.scope == ScopedSlider.scope(list) && pictureInputCurrent(list?.scopedWindowSwitch)) {
                    listener.onScopedSlider(message)
                }
            }
            Kind.SCREEN_SIGN_IN -> {
                if (target.pin == null || target.plain) return
                when (m.payload.firstOrNull()?.toInt()) {
                    ScreenSignIn.HANDOFF, ScreenSignIn.CLOSE, ScreenSignIn.ERROR ->
                        ScreenSignIn.parse(m.payload)?.let(::observeScreenSignIn)
                }
                listener.onScreenSignIn(m.payload)
            }
            Kind.MAC_TERMINAL -> receiveMacTerminal(m.payload)
            Kind.FILE_TRANSFER -> {
                if (paired && goodbye == null) listener.onFileTransfer(m.payload)
            }
            Kind.APPROVAL -> {
                if (ApprovalPhone.mayPresent(paired, goodbye != null, windowList != null, windowList?.locked)) {
                    listener.onApproval(m.payload)
                }
            }
            else -> listener.onOther(m.kind, m.payload)
        }
    }

    private fun onWindowList(received: WindowList) {
        val scoped = if (!paired) received.copy(macTerminal = null, macTerminalResume = null, macTerminalPersistence = null, terminalKeyExtras = null, scopedFieldTap = null, fieldTap = null, fieldTapScope = null, scopedSlider = null, scopedWindowSwitch = null, scopedWindowSwitchFailed = false, scopedFrameRate = null) else received
        val list = if (!supportsViewerModes && scoped.viewerModes != null) scoped.copy(viewerModes = null) else scoped
        val previous = windowList
        val desktopChanged = (previous?.active == Source.Desktop || list.active == Source.Desktop) &&
            (previous?.active != list.active || previous?.scopedWindow != list.scopedWindow)
        if (previous?.viewerModes != list.viewerModes || previous?.launchID != list.launchID || desktopChanged ||
            (previous?.locked == true) != (list.locked == true) ||
            (previous?.offConsole == true) != (list.offConsole == true)) {
            viewerModeEpoch.incrementAndGet()
        }
        if (previous?.active != list.active || previous.launchID != list.launchID ||
            ScopedFieldTap.scope(previous) != ScopedFieldTap.scope(list)) ++fieldTapEpoch
        if (previous?.active != list.active || previous.launchID != list.launchID ||
            PhoneText.openTerminalComposerOnTap(previous) != PhoneText.openTerminalComposerOnTap(list)) {
            ++terminalGrantEpoch
        }
        if (TerminalShortcut.offered(previous) != TerminalShortcut.offered(list)) ++terminalExtrasEpoch
        val scopeChanged = previous?.scopedWindowSwitch != list.scopedWindowSwitch
        val windowFocus = ScopedFieldFocus.scope(list)
        val mirrorFocus = ScopedFieldFocus.mirrorControlScope(list)
        val storedFocus = scopedFieldFocus
        if (scopeChanged || previous?.active != list.active || previous.launchID != list.launchID ||
            (windowFocus == null && mirrorFocus == null) ||
            (storedFocus != null && storedFocus.scope != windowFocus && storedFocus.scope != mirrorFocus)) {
            scopedFieldFocus = null
        }
        if (scopeChanged) scopedPictureScope = null
        synchronized(viewerModeLock) {
            synchronized(macTerminalLock) {
                windowList = list
                if (!MacTerminal.offered(list) || previous?.launchID != list.launchID) revokeMacTerminal()
            }
            if (!viewerModeForeground && (previous?.viewerModes != list.viewerModes || previous?.launchID != list.launchID ||
                    previous?.active != list.active)) stopBackgroundMirrorControl(list)
        }
        val scope = list.scopedWindowSwitch
        if (scopeChanged && scope != null) {
            requestKeyframe { windowList?.scopedWindowSwitch == scope && scopedPictureScope != scope }
        }
        interactiveSignInGrant.updateAndGet { grant ->
            grant?.takeIf { matchesSignInGrant(list, it, display = true) }
        }
        synchronized(signInHandoffLock) {
            signInHandoff?.let { handoff ->
                if (!ScreenSignIn.matchesHandoffScope(list, handoff.grant.launchID, handoff.grant.token, handoff.unlocked)) {
                    handoff.revoked = true
                } else if (list.locked != true) {
                    handoff.unlocked = true
                }
            }
        }
        listener.onWindowList(list)
        if (!HostScope.autoDesktop(list, autoDesktop)) return
        val now = System.currentTimeMillis()
        if (now - lastAutoDesktop < 10_000) return
        if (previous?.active is Source.Window) {
            // A watched window closed: give the person 2 s to pick something else.
            val pickBefore = lastPick
            if (!ended.get()) try { timers.schedule({
                if (windowList?.active == Source.None && lastPick == pickBefore && !ended.get()) {
                    lastAutoDesktop = System.currentTimeMillis()
                    sendJson(Kind.SELECT_SOURCE, Source.Desktop.toJson())
                }
            }, 2, TimeUnit.SECONDS) } catch (_: java.util.concurrent.RejectedExecutionException) {}
        } else {
            lastAutoDesktop = now
            sendJson(Kind.SELECT_SOURCE, Source.Desktop.toJson())
        }
    }

    // --- Timers ---

    private fun ping() {
        if (ended.get() || backgroundPaused) return
        val silentFor = (System.nanoTime() - lastReceived) / 1_000_000
        val isEmbedded = target.host == "embedded"
        val limit = if (isEmbedded) maxOf(16_000L, 6L * worstRtt) else maxOf(6_000L, 4L * worstRtt)
        if (silentFor > limit) {
            end(null, IOException("The Mac stopped answering."))
            return
        }
        synchronized(creditLock) {
            val now = System.nanoTime()
            sendViewerCredit(now)
            val waiting = creditWaitingSince
            if (waiting != null && now - waiting >= 1_000_000_000L &&
                now - (creditLastKeyframeRequest ?: waiting) >= 1_000_000_000L) {
                creditLastKeyframeRequest = now
                send(Kind.KEYFRAME_REQUEST)
            }
        }
        val b = ByteBuffer.allocate(8).putDouble(System.nanoTime() / 1e9).array()
        send(Kind.PING, b)
    }

    private fun stats() {
        if (ended.get()) return
        val fps: Int; val age: Int; val ageMax: Int; val rtt: Int; val rttMax: Int
        synchronized(statsLock) {
            fps = framesThisSecond
            framesThisSecond = 0
            age = median(frameAges); ageMax = frameAges.maxOrNull() ?: -1
            rtt = median(rtts); rttMax = rtts.maxOrNull() ?: -1
            if (rttMax > 0) worstRtt = rttMax
            frameAges.clear(); rtts.clear()
        }
        lastFps = fps
        sendJson(Kind.CLIENT_STATS, Payloads.clientStats(fps, age, rtt, deviceName, ageMax, rttMax))
    }

    private fun median(l: List<Int>): Int = if (l.isEmpty()) -1 else l.sorted()[l.size / 2]

    private fun end(bye: Goodbye?, error: Throwable?) {
        if (!ended.compareAndSet(false, true)) return
        synchronized(macTerminalLock) { revokeMacTerminal(sendClose = false) }
        interactiveSignInGrant.set(null)
        synchronized(signInHandoffLock) { signInHandoff = null }
        timers.shutdownNow()
        writer.shutdown()
        try { socket?.close() } catch (_: Exception) {}
        val said = bye ?: goodbye
        // In TLS 1.3 the device's handshake completes before the Mac has judged its key, so a Mac
        // that no longer trusts this device answers the first read with an alert. A pinned session
        // that dies that way before its first window list was refused, not lost: never redial it.
        // On the device's side that is a TLS alert, or a broken pipe or reset on the hello's write.
        val early = (System.nanoTime() - connectedAt) < 3_000_000_000L
        val refused = said == null && windowList == null && target.pin != null && !target.plain &&
            (error is javax.net.ssl.SSLException || (early && error is IOException))
        listener.onEnded(said, if (said != null) null else if (refused) Refused(error) else error)
    }

    /** The Mac refused this device's key (removed, or it was set up again): pair again. */
    class Refused(cause: Throwable) : IOException("The Mac refused this device's key.", cause)
}
