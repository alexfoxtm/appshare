package sill.protocol

/**
 * The JSON payloads, in the exact shapes Swift's Codable gives them (Sources/StreamProtocol):
 * an enum case with associated values is an object keyed by the case, unlabeled values are `_0`.
 */
sealed class Source {
    object None : Source()
    object Desktop : Source()
    data class Window(val id: Long) : Source()

    fun toJson(): Map<String, Any?> = when (this) {
        None -> mapOf("none" to emptyMap<String, Any?>())
        Desktop -> mapOf("desktop" to emptyMap<String, Any?>())
        is Window -> mapOf("window" to mapOf("_0" to id))
    }

    companion object {
        fun fromJson(m: Map<String, Any?>?): Source = when {
            m == null -> None
            m.containsKey("desktop") -> Desktop
            m.containsKey("window") -> m.obj("window")?.long("_0")?.let { Window(it) } ?: None
            else -> None
        }
    }
}

data class WindowInfo(val id: Long, val title: String, val appName: String, val bundleID: String,
                      val width: Int, val height: Int)

data class WindowList(
    val macName: String,
    val windows: List<WindowInfo>,
    val active: Source,
    val launchID: String?,
    val hostVersion: String?,
    val protocol: Int?,
    val gestures: Int?,
    val clipboard: Int?,
    /** PR 415 `WindowList.microphone`: 1 takes kind 48, 0 has it switched off, null from Sill 0.6.2. */
    val microphone: Int? = null,
    /**
     * 1 when the host applies kind 8's optional pen fields to the pointer it posts
     * (`WindowList.pointerTilt`, `PointerTilt.GENERATION`). Absent from an older host, to which the
     * stylus used as the mouse sends no pressure or tilt.
     */
    val pointerTilt: Int? = null,
    /**
     * True when the host, not the phone, chooses the one window. Omitted by a stock Sill host.
     * Set even before the Mac has approved a window.
     */
    val scopedWindow: Boolean? = null,
    /** 1 grants terminal input. 0 reports that requested iTerm2 input is unavailable. */
    val terminalInput: Int? = null,
    /**
     * Opaque lowercase UUID for one verified focused text target inside the approved window.
     * Omitted, or any other shape, is no grant. A different value replaces the previous grant.
     */
    val scopedField: String? = null,
    /** True while the Mac is locked or nobody is on its console. Omitted otherwise. */
    val locked: Boolean? = null,
    /** Token for this window's selected-app sound, available only to a capable peer. */
    val scopedAudio: String? = null,
    /** A verified focused target that accepts incremental inline edits. */
    val inlineField: InlineField.Grant? = null,
    /**
     * Kind 202 advertisement. Absent on a stock host. A bad version is ignored with the rest of
     * the list, so one picker object cannot fail the window list.
     */
    val windowPicker: WindowPicker.Advertised? = null,
    val scopedMic: String? = null,
    /**
     * 1 when this host fits the shared window to the device's usable picture (`fitSharedWindow`).
     * Sent on the waiting list and the active list of a paired session. Absent on a whole-host list.
     */
    val scopedViewport: Int? = null,
    /**
     * 1 when a finger on the shared picture scrolls that window continuously.
     * Kind 8 `scroll` is one step in visible fractions, both axes, natural sign, bracketed by
     * `scrollGesture`. Absent or any other value keeps the legacy vertical page.
     */
    val scopedScroll: Int? = null,
    /**
     * The sidebar seam of the live unlocked Claude window, in fractions of that picture.
     * Absent unless the token is a lowercase UUID and the rectangle is finite, inside the
     * picture, and narrow enough to be a divider. Any other window omits it.
     */
    val scopedDivider: ScopedDivider.Rect? = null,
    val offConsole: Boolean? = null,
    /**
     * Lowercase UUID for in-app sign-in on this locked, on-console session.
     * Absent unless the phone's hello said `screenSignIn` 1. Any other shape is no offer.
     */
    val screenSignIn: String? = null,
    val screenSignInDisplay: Int? = null,
    val screenSignInStatus: ScreenSignIn.Feedback? = null,
    val screenSignInHandoff: Int? = null,
    /** 1 permits additional Control keys and named shortcuts for the current iTerm2 grant. */
    val terminalKeyExtras: Int? = null,
    val scopedMicSetup: ScopedMicrophoneSetup? = null,
    val scopedFieldTap: Int? = null,
    val fieldTap: String? = null,
    val fieldTapScope: String? = null,
    /** 1 ([ScopedSlider.GENERATION]) beside [fieldTapScope]: kind 219 is live for that scope. */
    val scopedSlider: Int? = null,
    val scopedWindowSwitch: String? = null,
    val sessionCheck: Boolean = false,
    val siblingWindowPreviews: Boolean? = null,
    val scopedWindowSwitchFailed: Boolean = false,
    val scopedFieldFocus: Int? = null,
    val macTerminal: Int? = null,
    val macTerminalResume: Int? = null,
    val macTerminalPersistence: Int? = null,
    val galaxyUpdate: Int? = null,
    /**
     * Host ack for this share's cadence. Present only for the live approved grant while the
     * Mac is pacing that window. Absent on an older host. The menu's check is this `full` value.
     */
    val scopedFrameRate: ScopedFrameRate? = null,
    /** 1 when this catalog is the verified Virtual Desktop. Older hosts omit it. */
    val virtualDesktop: Int? = null,
    val viewerModes: ViewerModes.State? = null,
    /** 1 when this Mac serves its Dock's apps (kind 218, [MacDock]). Absent on an older Mac. */
    val macDock: Int? = null,
) {
    companion object {
        fun parse(payload: ByteArray): WindowList? {
            val m = Json.parseObject(payload) ?: return null
            val windows = m.list("windows")?.mapNotNull { e ->
                @Suppress("UNCHECKED_CAST") val w = e as? Map<String, Any?> ?: return@mapNotNull null
                WindowInfo(
                    id = w.long("id") ?: return@mapNotNull null,
                    title = w.str("title") ?: "",
                    appName = w.str("appName") ?: "",
                    bundleID = w.str("bundleID") ?: "",
                    width = w.long("width")?.toInt() ?: 0,
                    height = w.long("height")?.toInt() ?: 0,
                )
            } ?: emptyList()
            val active = Source.fromJson(m.obj("active"))
            val scopedWindow = m.bool("scopedWindow")
            val locked = m.bool("locked")
            val terminalInput = m.long("terminalInput")?.takeIf { it == 0L || it == 1L }?.toInt()
            val signIn = m.str("screenSignIn")?.takeIf(ScreenSignIn::validToken)
            val signInDisplay = ScreenSignIn.DISPLAY_GENERATION.takeIf {
                signIn != null && m["screenSignInDisplay"] == it.toLong()
            }
            val picker = WindowPicker.parse(m.obj("windowPicker"))
            val fieldTapGeneration = ScopedFieldTap.GENERATION.takeIf { m["scopedFieldTap"] == it.toLong() }
            val fieldTapScope = m.str("fieldTapScope")?.takeIf { fieldTapGeneration != null && ScopedField.validToken(it) }
            val scopedUnlockedWindow = scopedWindow == true && locked != true && active is Source.Window
            val approvedGrant = m.str(WindowPicker.SCOPED_SWITCH_KEY)?.takeIf {
                scopedUnlockedWindow && ScopedField.validToken(it)
            }
            return WindowList(
                macName = m.str("macName") ?: "Mac",
                macTerminal = MacTerminal.GENERATION.takeIf { m["macTerminal"] == it.toLong() },
                macTerminalResume = MacTerminal.RESUME_GENERATION.takeIf { m["macTerminalResume"] == it.toLong() },
                macTerminalPersistence = MacTerminal.PERSISTENCE_GENERATION.takeIf { m["macTerminalPersistence"] == it.toLong() },
                galaxyUpdate = AppUpdate.GENERATION.takeIf { m["galaxyUpdate"] == it.toLong() },
                windows = windows,
                active = active,
                launchID = m.str("launchID"),
                hostVersion = m.str("hostVersion"),
                protocol = m.long("protocol")?.toInt(),
                gestures = m.long("gestures")?.toInt(),
                clipboard = m.long("clipboard")?.toInt(),
                microphone = m.long("microphone")?.toInt(),
                pointerTilt = m.long("pointerTilt")?.toInt(),
                scopedWindow = scopedWindow,
                scopedWindowSwitchFailed = scopedWindow == true && locked != true && m.bool("scopedWindowSwitchFailed") == true,
                scopedFieldFocus = ScopedFieldFocus.GENERATION.takeIf { m["scopedFieldFocus"] == it.toLong() },
                scopedWindowSwitch = approvedGrant,
                sessionCheck = approvedGrant != null && m["sessionCheck"] == 1L,
                siblingWindowPreviews = if (approvedGrant != null) m["siblingWindowPreviews"] as? Boolean else null,
                scopedFrameRate = ScopedFrameRate.advertised(
                    scopedWindow, locked, m.bool("offConsole"), active, approvedGrant, m.obj("scopedFrameRate"),
                ),
                terminalInput = terminalInput,
                terminalKeyExtras = TerminalShortcut.GENERATION.takeIf {
                    scopedUnlockedWindow && terminalInput == 1 &&
                        m["terminalKeyExtras"] == it.toLong()
                },
                scopedField = m.str("scopedField"),
                scopedFieldTap = fieldTapGeneration,
                fieldTap = m.str("fieldTap")?.takeIf { fieldTapScope != null && ScopedField.validToken(it) },
                fieldTapScope = fieldTapScope,
                scopedSlider = ScopedSlider.GENERATION.takeIf { fieldTapScope != null && m["scopedSlider"] == it.toLong() },
                locked = locked,
                offConsole = m.bool("offConsole"),
                scopedAudio = m.str("scopedAudio"),
                scopedMic = m.str("scopedMic")?.takeIf(ScopedField::validToken),
                scopedMicSetup = if (scopedUnlockedWindow)
                    ScopedMicrophoneSetup.entries.find { it.wire == m.str("scopedMicSetup") } else null,
                inlineField = InlineField.parseGrant(m.obj("inlineField")),
                windowPicker = picker,
                viewerModes = if (locked != true && m.bool("offConsole") != true)
                    ViewerModes.parse(m.obj(ViewerModes.KEY)) else null,
                scopedViewport = m.long("scopedViewport")?.toInt(),
                scopedScroll = m.long("scopedScroll")?.toInt(),
                scopedDivider = ScopedDivider.advertised(windows, active, scopedWindow, locked, m.obj("scopedDivider")),
                screenSignIn = signIn,
                screenSignInDisplay = signInDisplay,
                screenSignInStatus = ScreenSignIn.Feedback.entries.find { it.wire == m.str("screenSignInStatus") },
                virtualDesktop = WindowPicker.exactOne(m["virtualDesktop"]),
                macDock = WindowPicker.exactOne(m["macDock"]),
                screenSignInHandoff = ScreenSignIn.HANDOFF_GENERATION.takeIf {
                    signInDisplay != null && locked == true && m.bool("offConsole") != true &&
                        scopedWindow == true && active == Source.None && picker == null &&
                        m.str("launchID") != null && m["screenSignInHandoff"] == it.toLong()
                },
            )
        }
    }
}

/**
 * What a window list allows this phone to do.
 *
 * A stock host omits [WindowList.scopedWindow]. The phone may then pick the Desktop, a window,
 * or an app, and it may send text. A fork host sets `scopedWindow` before it has approved a
 * window: the phone waits, and it does not offer those whole-Mac commands. Text is sent only
 * once that host says `terminalInput` 1 for the approved, unlocked window.
 *
 * [inlineGrant] takes precedence over the legacy [fieldGrant]. When either is current, pointer and
 * scroll still go to the Mac, and field text uses its own kind instead of kind 8. The app's own
 * Send is a tap on the picture. iTerm text is independent ([allowsText]).
 */
object HostScope {
    const val WAITING = "Waiting for the Mac to share a window"

    fun isScoped(list: WindowList?): Boolean = list?.scopedWindow == true

    fun wholeHost(list: WindowList?): Boolean = list?.scopedWindow != true

    /** The Desktop pick a stock host gets when nothing is streaming. Never while scoped. */
    fun autoDesktop(list: WindowList, enabled: Boolean): Boolean =
        enabled && list.scopedWindow != true && list.active == Source.None

    /**
     * Literal text for the terminal path. Stock hosts take it. A scoped host takes it only for
     * the approved window, with terminal input generation 1, and not while the Mac is locked.
     * Independent of [fieldGrant].
     */
    fun allowsText(list: WindowList?): Boolean {
        if (list?.scopedWindow != true) return true
        if (list.locked == true) return false
        if (list.terminalInput != 1) return false
        return list.active is Source.Window
    }

    /**
     * The one field the host has verified in the approved, unlocked window. Null when the list
     * is not that window, the Mac is locked, or [WindowList.scopedField] is missing or not a
     * lowercase UUID. Does not look at [WindowList.terminalInput].
     */
    fun fieldGrant(list: WindowList?): FieldGrant? {
        if (list?.scopedWindow != true || list.locked == true) return null
        if (inlineGrant(list) != null) return null
        val window = list.active as? Source.Window ?: return null
        val token = list.scopedField ?: return null
        if (!ScopedField.validToken(token)) return null
        return FieldGrant(token, window.id)
    }

    fun inlineGrant(list: WindowList?): InlineField.Grant? {
        if (list?.scopedWindow != true || list.locked == true || list.active !is Source.Window) return null
        return list.inlineField
    }

    /**
     * Kind 8. Pointer and scroll still go while a field is granted, so the person can tap the
     * app's Send. The granted editor uses its own acknowledged text path.
     */
    fun acceptsRemoteInput(list: WindowList?, event: Map<String, Any?>): Boolean {
        if (event.containsKey("terminalShortcut")) return TerminalShortcut.offered(list) && TerminalShortcut.recognizes(event)
        if ((inlineGrant(list) != null || fieldGrant(list) != null) &&
            (event.containsKey("text") || event.containsKey("key"))) return false
        if (isScoped(list) && TerminalShortcut.isExtraControlKey(event)) return TerminalShortcut.offered(list)
        if (event.containsKey("text") && !allowsText(list)) return false
        return true
    }
}

data class FieldGrant(val token: String, val windowId: Long)

data class AppInfo(val name: String, val bundleID: String)

data class Goodbye(val reason: String, val message: String?, val minimumVersion: String?, val reconnect: Boolean?) {
    companion object {
        const val REMOVED = "removed"
        const val REMOTE_OFF = "remoteOff"
        const val INTERNET_OFF = "internetOff"
        const val QUIT = "quit"
        const val BUSY = "busy"
        const val PAIRING_REQUIRED = "pairingRequired"
        const val UPDATE = "update"
        /** The Mac closed this socket because the phone chose another window. Reconnect once. */
        const val WINDOW_SWITCH = "windowSwitch"
        const val SIBLING_FOLLOW = "siblingFollow"

        fun parse(payload: ByteArray): Goodbye? {
            val m = Json.parseObject(payload) ?: return null
            return Goodbye(m.str("reason") ?: return null, m.str("message"), m.str("minimumVersion"), m.bool("reconnect"))
        }
    }

    /** Words for the connect screen, and whether to dial again by itself. */
    fun describe(macName: String, device: String): Pair<String, Boolean> = when (reason) {
        QUIT -> "$macName quit AppShare." to false
        REMOVED -> "$macName removed this $device. Tap it to pair again." to false
        PAIRING_REQUIRED -> "$macName now asks devices to pair. Tap it to pair this $device." to false
        REMOTE_OFF -> "Remote Access is off on $macName." to false
        INTERNET_OFF -> "$macName no longer accepts connections from the internet." to false
        BUSY -> "$macName has too many devices connected. Trying again…" to true
        else -> (message?.take(300)?.takeIf { it.isNotBlank() } ?: "$macName closed the connection ($reason).") to (reconnect == true)
    }
}

enum class PointerAction(val wire: String) { MOVE("move"), LEFT_DOWN("leftDown"), LEFT_UP("leftUp"), RIGHT_DOWN("rightDown"), RIGHT_UP("rightUp") }

/** `WindowList.pointerTilt`: 1 is a host that applies kind 8's pen fields ([Input.pointer]). */
object PointerTilt { const val GENERATION = 1 }

enum class ScrollPhase(val wire: String) { BEGAN("began"), ENDED("ended"), MOMENTUM_BEGAN("momentumBegan"), MOMENTUM_ENDED("momentumEnded") }

/** Kind 8 payloads (Input.swift's InputEvent). Positions are fractions of the video frame. */
object Input {
    fun pointer(action: PointerAction, x: Double, y: Double, pen: Map<String, Any?>? = null): Map<String, Any?> =
        mapOf("pointer" to linkedMapOf<String, Any?>("_0" to action.wire, "x" to x, "y" to y)
            .apply { if (pen != null) put("pen", pen) })

    /**
     * A pen's reading on a pointer event ([WindowList.pointerTilt]): pressure 0..1, altitude in
     * radians (π/2 upright) and azimuth in the frame. Each is left out when the device did not
     * report it, so a host reads it as absent rather than zero.
     */
    fun pen(pressure: Double?, altitude: Double?, azimuth: Double?): Map<String, Any?> =
        linkedMapOf<String, Any?>().apply {
            if (pressure != null) put("p", pressure)
            if (altitude != null) put("alt", altitude)
            if (azimuth != null) put("az", azimuth)
        }

    fun scroll(x: Double, y: Double, dx: Double, dy: Double): Map<String, Any?> =
        mapOf("scroll" to linkedMapOf("x" to x, "y" to y, "dx" to dx, "dy" to dy))

    fun scrollGesture(phase: ScrollPhase, x: Double, y: Double): Map<String, Any?> =
        mapOf("scrollGesture" to linkedMapOf("_0" to phase.wire, "x" to x, "y" to y))

    /** "\n", "\t" and "\u0008" (backspace) arrive at the Mac as those keys. */
    fun text(s: String): Map<String, Any?> = mapOf("text" to mapOf("_0" to s))

    /** A key by USB HID usage, with CGEventFlags-style modifier bits ([Modifiers]). */
    fun key(hidUsage: Int, down: Boolean, modifiers: Long): Map<String, Any?> =
        mapOf("key" to linkedMapOf("hidUsage" to hidUsage, "down" to down, "modifiers" to modifiers))

    fun terminalShortcut(shortcut: TerminalShortcut): Map<String, Any?> =
        mapOf("terminalShortcut" to mapOf("_0" to shortcut.wire))
}

object Modifiers {
    const val SHIFT = 1L shl 17
    const val CONTROL = 1L shl 18
    const val OPTION = 1L shl 19
    const val COMMAND = 1L shl 20
}

object Payloads {
    fun hello(appVersion: String, build: String, device: String, scopedAudio: Boolean = false,
              scopedScroll: Boolean = false, scopedDivider: Boolean = false,
              screenSignIn: Boolean = false, inlineBackspace: Boolean = false,
              terminalInputFeedback: Boolean = false, scopedFieldContinuation: Boolean = false,
              terminalKeyExtras: Boolean = false, scopedMicSetup: Boolean = false,
              inlineLiteralInput: Boolean = false, scopedFieldTap: Boolean = false, scopedSlider: Boolean = false,
              inlineSubmit: Boolean = false, scopedSiblingFollow: Boolean = false,
              scopedWindowSwitch: Boolean = false, scopedFieldFocus: Boolean = false,
              compactQuality: Boolean = false, fileReceive: Boolean = false, macTerminal: Boolean = false,
              virtualDesktop: Boolean = false, sessionCheck: Boolean = false,
              sessionThumbnails: Boolean = false, viewerModes: Boolean = false,
              mirrorAutomaticControl: Boolean = false, approval: Boolean = false): Map<String, Any?> =
        linkedMapOf<String, Any?>("appVersion" to appVersion, "build" to build, "protocol" to 1, "device" to device.take(64)).apply {
            if (scopedScroll) put("scopedScroll", 1)
            if (sessionCheck) put("sessionCheck", 1)
            if (sessionThumbnails) put(SessionThumbnails.KEY, SessionThumbnails.GENERATION)
            if (viewerModes) put(ViewerModes.KEY, ViewerModes.VERSION)
            if (viewerModes && mirrorAutomaticControl) put(ViewerModes.AUTOMATIC_CONTROL_KEY, ViewerModes.VERSION)
            if (viewerModes) put("mirrorWorkspaces", 1)
            if (scopedSiblingFollow) put("scopedSiblingFollow", 1)
            if (scopedWindowSwitch) put(WindowPicker.SCOPED_SWITCH_KEY, WindowPicker.SCOPED_SWITCH_GENERATION)
            if (compactQuality) {
                put("compactQuality", 1)
                put("viewerCredit", 1)
            }
            if (fileReceive) put("fileReceive", FileTransfer.GENERATION)
            if (macTerminal) {
                put("macTerminal", MacTerminal.GENERATION)
                put("macTerminalResume", MacTerminal.RESUME_GENERATION)
                put("macTerminalPersistence", MacTerminal.PERSISTENCE_GENERATION)
            }
            if (virtualDesktop) put("virtualDesktop", 1)
            if (scopedWindowSwitch && scopedFieldFocus) {
                put("scopedFieldFocus", ScopedFieldFocus.GENERATION)
                put("mirrorFieldFocus", 1)
                put("mirrorFieldTap", ScopedFieldTap.MIRROR_GENERATION)
            }
            if (scopedDivider) put("scopedDivider", ScopedDivider.GENERATION)
            if (inlineBackspace) put("inlineBackspace", InlineField.BACKSPACE_GENERATION)
            if (inlineLiteralInput) put("inlineLiteralInput", InlineField.LITERAL_INPUT_GENERATION)
            if (inlineSubmit) put("inlineSubmit", InlineField.SUBMIT_GENERATION)
            if (terminalInputFeedback) put("terminalInputFeedback", 1)
            if (terminalKeyExtras) put("terminalKeyExtras", TerminalShortcut.GENERATION)
            if (scopedMicSetup) put("scopedMicSetup", ScopedMicrophoneSetup.GENERATION)
            if (scopedFieldContinuation) put("scopedFieldContinuation", ScopedField.CONTINUATION_GENERATION)
            if (scopedFieldTap) put("scopedFieldTap", ScopedFieldTap.GENERATION)
            if (scopedFieldTap && scopedSlider) put("scopedSlider", ScopedSlider.GENERATION)
            if (screenSignIn) {
                put("screenSignIn", ScreenSignIn.GENERATION)
                put("screenSignInAccount", ScreenSignIn.ACCOUNT_GENERATION)
                put("screenSignInDisplay", ScreenSignIn.DISPLAY_GENERATION)
                put("screenSignInFeedback", ScreenSignIn.FEEDBACK_GENERATION)
                put("screenSignInHandoff", ScreenSignIn.HANDOFF_GENERATION)
            }
            if (scopedAudio) {
                put("scopedAudio", AudioPlaybackWire.SCOPED_GENERATION)
                put("audio", listOf(AudioPlaybackWire.AAC_ELD))
            }
            if (approval) put("approval", 1)
        }

    /**
     * The stream panel's size in points (dp here). `scale` nil leaves the Mac's windows alone.
     * `fitSharedWindow` true is sent only after this session's list said `scopedViewport` 1.
     * False and null omit the key, which leaves a one-window host's frame alone.
     * Cadence is not a field of this cached viewport. [ScopedFrameRate.command] sends it once.
     */
    fun viewport(
        width: Double,
        height: Double,
        fps: Int,
        scale: Double? = null,
        fitSharedWindow: Boolean? = null,
        virtualDesktopTurn: Int? = null,
        virtualDesktopCustom: Boolean? = null,
    ): Map<String, Any?> {
        val m = linkedMapOf<String, Any?>("width" to width, "height" to height)
        if (scale != null) m["scale"] = scale
        m["fps"] = fps
        if (fitSharedWindow == true) m["fitSharedWindow"] = true
        if (virtualDesktopTurn != null) m["virtualDesktopTurn"] = virtualDesktopTurn
        if (virtualDesktopCustom != null) m["virtualDesktopCustom"] = virtualDesktopCustom
        return m
    }

    fun clientStats(fps: Int, frameAgeMs: Int, rttMs: Int, device: String, frameAgeMaxMs: Int, rttMaxMs: Int) =
        linkedMapOf<String, Any?>("fps" to fps, "frameAgeMs" to frameAgeMs, "rttMs" to rttMs, "device" to device,
            "frameAgeMaxMs" to frameAgeMaxMs, "rttMaxMs" to rttMaxMs)

    fun launchApp(bundleID: String) = mapOf("bundleID" to bundleID)

    /** close, minimize or fullScreen */
    fun windowCommand(id: Long, action: String) = linkedMapOf("id" to id, "action" to action)
}

/** Kind 3 (window ID, then JPEG) and kind 4 (bundle ID, then PNG). */
object ImageBlob {
    fun thumbnail(d: ByteArray): Pair<Long, ByteArray>? {
        if (d.size <= 4) return null
        val id = ((d[0].toLong() and 0xFF) shl 24) or ((d[1].toLong() and 0xFF) shl 16) or
            ((d[2].toLong() and 0xFF) shl 8) or (d[3].toLong() and 0xFF)
        return id to d.copyOfRange(4, d.size)
    }

    fun icon(d: ByteArray): Pair<String, ByteArray>? {
        if (d.size <= 2) return null
        val len = ((d[0].toInt() and 0xFF) shl 8) or (d[1].toInt() and 0xFF)
        if (d.size <= 2 + len) return null
        return String(d, 2, len, Charsets.UTF_8) to d.copyOfRange(2 + len, d.size)
    }
}
