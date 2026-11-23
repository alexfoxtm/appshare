package sill.protocol

/** Kind 203 replaces the device's segment and can explicitly backspace before it. */
object InlineField {
    const val MAX_UTF8 = 8192
    const val BACKSPACE_GENERATION = 1
    const val LITERAL_INPUT_GENERATION = 1
    const val SUBMIT_GENERATION = 1
    const val MAX_BACKSPACE = 64

    data class Grant(
        val token: String,
        val revision: Long,
        val multiline: Boolean = true,
        val backspace: Int? = null,
        val replaces: String? = null,
        val literalInput: Int? = null,
        val submit: Int? = null,
    )
    data class Edit(
        val token: String,
        val revision: Long,
        val text: String,
        val backspace: Int? = null,
        val submit: Boolean? = null,
    ) {
        fun wire(): ByteArray = Json.bytes(linkedMapOf("token" to token, "revision" to revision, "text" to text).apply {
            if (backspace != null) put("backspace", backspace)
            if (submit == true) put("submit", true)
        })
    }
    enum class Outcome { APPLIED, REFUSED, UNKNOWN }
    data class Ack(val token: String, val revision: Long, val outcome: Outcome)

    fun parseGrant(map: Map<String, Any?>?): Grant? {
        val token = map?.str("token")?.takeIf(ScopedField::validToken) ?: return null
        val revision = (map["revision"] as? Long)?.takeIf { it >= 0 } ?: return null
        val backspace = BACKSPACE_GENERATION.takeIf { map["backspace"] == it.toLong() }
        val replaces = map.str("replaces")?.takeIf {
            backspace != null && it != token && ScopedField.validToken(it)
        }
        val literalInput = LITERAL_INPUT_GENERATION.takeIf { map["literalInput"] == it.toLong() }
        val submit = SUBMIT_GENERATION.takeIf { map["submit"] == it.toLong() }
        return Grant(token, revision, map["multiline"] as? Boolean ?: true, backspace, replaces, literalInput, submit)
    }

    fun parseAck(payload: ByteArray): Ack? {
        val map = Json.parseObject(payload) ?: return null
        val grant = parseGrant(map) ?: return null
        val outcome = when (map.str("outcome")) {
            "applied" -> Outcome.APPLIED
            "refused" -> Outcome.REFUSED
            "unknown" -> Outcome.UNKNOWN
            else -> return null
        }
        return Ack(grant.token, grant.revision, outcome)
    }

    fun validText(text: String): Boolean {
        if (text.length > MAX_UTF8) return false
        if (!Charsets.UTF_8.newEncoder().canEncode(text)) return false
        return text.toByteArray(Charsets.UTF_8).size <= MAX_UTF8 && text.all { character ->
            character == '\n' || character == '\t' || (character >= ' ' &&
                character !in '\u007f'..'\u009f' && character !in '\u2028'..'\u202e')
        }
    }

    fun normalize(text: String): String = text.replace("\r\n", "\n").replace('\r', '\n')
}

/**
 * One live editor on one connection. Composing and committed text both update the desired segment.
 * Only the matching applied receipt advances the request revision or releases a queued correction.
 */
class InlineFieldEditor {
    data class Target(val session: Long, val windowId: Long, val token: String, val launchID: String?)
    enum class Failure { TARGET_LOST, INVALID_TEXT, UNAVAILABLE, REFUSED, UNKNOWN }

    var target: Target? = null
        private set
    var failure: Failure? = null
        private set
    var pending: InlineField.Edit? = null
        private set
    private var revision = 0L
    private var acknowledged = ""
    private var desired = ""
    private var queuedBackspaces = 0L
    private var queuedSubmit = false
    private var supportsBackspace = false
    private var supportsSubmit = false
    private var needsFreshGrant = false

    val canEdit get() = target != null && (failure == null || failure == Failure.INVALID_TEXT)
    val canBackspace get() = canEdit && supportsBackspace
    val canSubmit get() = canEdit && supportsSubmit
    val segment get() = desired

    /** True when a clean grant was directly replaced by a new baseline for the same field. */
    fun observe(session: Long, list: WindowList?): Boolean {
        val window = list?.active as? Source.Window
        val grant = HostScope.inlineGrant(list)
        val previous = target
        val next = if (grant != null && window != null) Target(session, window.id, grant.token, list.launchID) else null
        if (next == previous && next != null && grant != null) {
            val newestExpected = pending?.revision?.plus(1) ?: revision
            val backspaceOffered = grant.backspace == InlineField.BACKSPACE_GENERATION
            val submitOffered = grant.submit == InlineField.SUBMIT_GENERATION && !grant.multiline
            if (grant.revision > newestExpected || !backspaceOffered &&
                (queuedBackspaces > 0 || pending?.backspace != null)) stop(Failure.UNKNOWN)
            supportsBackspace = backspaceOffered
            supportsSubmit = submitOffered
            if (!submitOffered) queuedSubmit = false
            return false
        }
        if (previous == null && next == null) return false
        val unconfirmed = pending != null || desired != acknowledged || queuedBackspaces > 0 || queuedSubmit
        val cleanReplacement = previous != null && next != null && grant != null &&
            previous.session == next.session && previous.windowId == next.windowId &&
            !previous.launchID.isNullOrBlank() && previous.launchID == next.launchID &&
            previous.token != next.token && previous.token == grant.replaces && grant.revision == 0L &&
            supportsBackspace && grant.backspace == InlineField.BACKSPACE_GENERATION &&
            !unconfirmed && failure == null && !needsFreshGrant
        target = next
        pending = null
        desired = ""
        acknowledged = ""
        queuedBackspaces = 0
        queuedSubmit = false
        needsFreshGrant = false
        supportsBackspace = grant?.backspace == InlineField.BACKSPACE_GENERATION
        supportsSubmit = grant?.submit == InlineField.SUBMIT_GENERATION && grant.multiline == false
        revision = grant?.revision ?: 0
        failure = if (unconfirmed) Failure.TARGET_LOST else null
        return cleanReplacement
    }

    fun begin(): Boolean {
        if (failure == Failure.TARGET_LOST) failure = null
        return canEdit
    }

    /**
     * A retained native editor can keep editing while a receipt is pending. A replacement
     * must wait to learn which segment is actually on the Mac before taking its initial text.
     * A backspace-capable grant requires a fresh token after an unknown outcome.
     */
    fun reopen(reusingInput: Boolean = false): Boolean {
        if (target == null || needsFreshGrant || (!reusingInput && pending != null)) return false
        if (failure != null && failure != Failure.INVALID_TEXT) failure = null
        return canEdit
    }

    fun change(text: String, backspaces: Int = 0, submit: Boolean = false): InlineField.Edit? {
        if (!canEdit) return null
        if (backspaces != 0 && (!canBackspace || backspaces !in 1..InlineField.MAX_BACKSPACE)) return null
        if (submit && !canSubmit) return null
        desired = InlineField.normalize(text)
        failure = if (InlineField.validText(desired)) null else Failure.INVALID_TEXT
        if (failure == null) {
            queuedBackspaces += backspaces.toLong()
            if (submit) queuedSubmit = true
        }
        return sendNext()
    }

    fun acknowledge(session: Long, ack: InlineField.Ack): InlineField.Edit? {
        val request = pending ?: return null
        val target = this.target ?: return null
        if (target.session != session || ack.token != request.token) return null
        val applied = ack.outcome == InlineField.Outcome.APPLIED
        if (ack.revision != request.revision + if (applied) 1 else 0) return null
        if (!applied) {
            stop(if (ack.outcome == InlineField.Outcome.REFUSED) Failure.REFUSED else Failure.UNKNOWN)
            return null
        }
        pending = null
        revision = ack.revision
        acknowledged = request.text
        return sendNext()
    }

    /** Keep the outstanding receipt valid while dropping any edits still staged behind it. */
    fun discardDeferred() {
        desired = pending?.text ?: acknowledged
        queuedBackspaces = 0
        queuedSubmit = false
        if (failure == Failure.INVALID_TEXT) failure = null
    }

    /** The writer proved these bytes never started writing. The revision is still usable. */
    fun discardUnsent(request: InlineField.Edit): Boolean {
        if (pending !== request) return false
        pending = null
        discardDeferred()
        return true
    }

    fun stop(cause: Failure) {
        if (cause == Failure.UNKNOWN) {
            needsFreshGrant = needsFreshGrant || supportsBackspace || pending?.backspace != null || queuedBackspaces > 0
            if (!needsFreshGrant) acknowledged = ""
        }
        pending = null
        desired = acknowledged
        queuedBackspaces = 0
        queuedSubmit = false
        failure = cause
    }

    private fun sendNext(): InlineField.Edit? {
        val target = target ?: return null
        if (pending != null || failure != null || revision == Long.MAX_VALUE ||
            desired == acknowledged && queuedBackspaces == 0L && !queuedSubmit) return null
        val backspaces = queuedBackspaces.coerceAtMost(InlineField.MAX_BACKSPACE.toLong()).toInt()
        queuedBackspaces -= backspaces.toLong()
        val submit = queuedSubmit && queuedBackspaces == 0L
        if (submit) queuedSubmit = false
        return InlineField.Edit(target.token, revision, desired, backspaces.takeIf { it > 0 }, submit.takeIf { it })
            .also { pending = it }
    }
}
