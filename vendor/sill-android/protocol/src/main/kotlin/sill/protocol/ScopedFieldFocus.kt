package sill.protocol

data class MirrorKeyboardChange(val open: Boolean, val close: Boolean, val automatic: Boolean)

/**
 * The viewer's Mirror keyboard and the Mac's field hints, kept the way App Windows keeps its keyboard: the current
 * text hint opens the keyboard when local input is ready, and opens it again when input comes back after it went
 * away (window focus, the grant's first frame, a sheet), until the person dismisses the keyboard or a later hint
 * replaces it. Once the person puts it away, only a text hint after their next picture tap opens it. With a host
 * that echoes tagged releases (`ViewerModes.Mirror.fieldTap`), only a text hint that echoes the latest admitted
 * release for its control scope opens it ([tapped]); an untagged one never does. The caller passes only hints for
 * the current control scope.
 */
class MirrorFieldKeyboard {
    /** The latest hint. A hint that does not follow it changes nothing. */
    var hint: ScopedFieldFocus? = null
        private set
    /** The current text hint still wants the keyboard. */
    private var wanted = false
    /** The open keyboard came from a hint, so a none or secure hint closes it. */
    var automatic = false
        private set
    /**
     * The person put the keyboard away ([putAway]) and has not tapped the picture since. The Mac answers a tap
     * with a later hint, so the answer to a tap made before they put it away can still arrive afterwards; until
     * the next picture tap no text hint opens the keyboard.
     */
    private var awaitingTap = false
    /**
     * The latest admitted release's control scope and token, with a host that echoes them. Cleared when the person
     * puts the keyboard away or changes what the Mac shows ([forgetTap]); a later release replaces it.
     */
    private var latestTap: Pair<String, String>? = null

    /**
     * A hint from the Mac. [ready]: local input can take keys for the hint's control scope now. [tagged]: the host
     * echoes tagged releases for this scope, so only the echo of the latest one may open the keyboard.
     */
    fun observe(next: ScopedFieldFocus, ready: Boolean, keyboardOpen: Boolean, tagged: Boolean = false): MirrorKeyboardChange {
        val previous = hint
        if (previous != null && previous.scope == next.scope && next.seq <= previous.seq) {
            return MirrorKeyboardChange(open = false, close = false, automatic = automatic)
        }
        hint = next
        val answersTap = if (tagged) next.fieldTap != null && latestTap == (next.scope to next.fieldTap) else !awaitingTap
        wanted = next.state == ScopedFieldFocus.State.TEXT && answersTap
        val change = ScopedFieldFocus.mirrorKeyboard(next.state, ready && answersTap, keyboardOpen, automatic)
        if (!change.open) automatic = change.automatic
        return change
    }

    /** Whether to open the keyboard for the current text hint now that local input may be ready again. */
    fun resumes(ready: Boolean, keyboardOpen: Boolean): Boolean =
        wanted && ready && !keyboardOpen && hint?.state == ScopedFieldFocus.State.TEXT

    /** The keyboard opened for a hint ([observe] or [resumes]). */
    fun opened() {
        automatic = true
    }

    /**
     * The keyboard went, or a pending open was given up. [deliberate]: the person dismissed it or changed what the
     * Mac shows, so the hint no longer opens it; otherwise local input only went away for now.
     */
    fun closed(deliberate: Boolean) {
        automatic = false
        if (deliberate) wanted = false
    }

    /** The person put the keyboard away (the system's Hide, the keyboard button, Back): closed deliberately, and
     *  held down until their next picture tap. */
    fun putAway() {
        closed(deliberate = true)
        awaitingTap = true
        latestTap = null
    }

    /**
     * A picture tap went to the Mac: the hint that answers it may open the keyboard. [scope] and [token]: the release
     * was tagged for that control scope, and only the hint echoing [token] answers it.
     */
    fun tapped(scope: String? = null, token: String? = null) {
        awaitingTap = false
        latestTap = if (scope != null && token != null) scope to token else null
    }

    /** The person changed what the Mac shows: no answer to an earlier release opens the keyboard. */
    fun forgetTap() {
        latestTap = null
    }
}

/** [fieldTap]: the token of the tagged Mirror release a text hint answers (`ScopedFieldTap.mirrorRelease`). */
data class ScopedFieldFocus(
    val scope: String, val seq: Long, val state: State, val frame: Frame? = null, val fieldTap: String? = null,
) {
    enum class State { NONE, TEXT, SECURE }
    data class Frame(val x: Double, val y: Double, val width: Double, val height: Double) {
        val valid get() = x >= 0 && y >= 0 && width > 0 && height > 0 && x + width <= 1 && y + height <= 1
    }

    fun follows(previous: ScopedFieldFocus?, expectedScope: String?) =
        scope == expectedScope && (previous?.scope != scope || seq > previous.seq)

    fun encodeInput(event: Map<String, Any?>, manual: Boolean = false): Map<String, Any?>? {
        if (manual != (state == State.NONE) || !accepts(event)) return null
        return WindowPicker.scopedPayload(event, scope) + ("scopedFieldFocusSeq" to seq) +
            if (manual) mapOf("scopedFieldManual" to true) else emptyMap()
    }

    companion object {
        const val GENERATION = 2
        private val navigationUsages = setOf(0x28, 0x29, 0x2a, 0x2b, 0x4c, 0x4f, 0x50, 0x51, 0x52, 0x58)

        fun scope(list: WindowList?): String? = list?.scopedWindowSwitch?.takeIf {
            list.scopedFieldFocus == GENERATION && list.scopedWindow == true &&
                list.locked != true && list.active is Source.Window && ScopedField.validToken(it)
        }

        /** Kind 207 for Full Screen Mirror. [scope] stays null for that list. */
        fun mirrorControlScope(list: WindowList?): String? {
            if (list?.scopedWindow != true || list.locked == true || list.active !is Source.Desktop) return null
            val mirror = list.viewerModes?.takeIf { it.active == "mirror" }?.mirror?.takeIf { it.canControl } ?: return null
            return mirror.controlScope?.takeIf(ScopedField::validToken)
        }

        /**
         * Whether a Mirror field hint should show the viewer's own keyboard.
         * Only text opens it. A `none` or secure hint closes it only when this hint opened it,
         * so a keyboard the person opened from the toolbar stays up. Control off does not open it.
         */
        fun mirrorKeyboard(state: State, controlOn: Boolean, keyboardOpen: Boolean, automatic: Boolean): MirrorKeyboardChange {
            if (state != State.TEXT) return MirrorKeyboardChange(open = false, close = automatic, automatic = false)
            if (!controlOn || keyboardOpen) return MirrorKeyboardChange(open = false, close = false, automatic = automatic)
            return MirrorKeyboardChange(open = true, close = false, automatic = true)
        }

        fun parse(payload: ByteArray): ScopedFieldFocus? {
            if (payload.size > 512) return null
            val body = Json.parseObject(payload) ?: return null
            val scope = body.str("scope")?.takeIf(ScopedField::validToken) ?: return null
            val seq = (body["seq"] as? Long)?.takeIf { it > 0 } ?: return null
            val state = when (body.str("state")) {
                "none" -> State.NONE
                "text" -> State.TEXT
                "secure" -> State.SECURE
                else -> return null
            }
            val frame = if (body["frame"] != null) {
                if (state != State.TEXT) return null
                val rect = body.obj("frame") ?: return null
                Frame(rect.double("x") ?: return null, rect.double("y") ?: return null,
                    rect.double("width") ?: return null, rect.double("height") ?: return null).takeIf { it.valid } ?: return null
            } else null
            val fieldTap = if (body["fieldTap"] != null) {
                if (state != State.TEXT) return null
                body.str("fieldTap")?.takeIf(ScopedField::validToken) ?: return null
            } else null
            return ScopedFieldFocus(scope, seq, state, frame, fieldTap)
        }

        private fun accepts(event: Map<String, Any?>): Boolean {
            if (event.size != 1) return false
            event.obj("text")?.str("_0")?.let {
                return it.isNotEmpty() && it.length <= 8192 && it.toByteArray().size <= 8192 &&
                    Charsets.UTF_8.newEncoder().canEncode(it) && it.none { unit ->
                        unit.isISOControl() || unit.code in 0x2028..0x2029 || unit.code in 0xf700..0xf8ff
                    }
            }
            val key = event.obj("key") ?: return false
            val usage = key["hidUsage"] as? Int ?: return false
            val modifiers = key["modifiers"] as? Long ?: return false
            return key.bool("down") != null && usage in navigationUsages &&
                modifiers and Modifiers.SHIFT.inv() == 0L
        }
    }
}
