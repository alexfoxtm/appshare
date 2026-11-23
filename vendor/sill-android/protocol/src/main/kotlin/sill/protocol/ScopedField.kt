package sill.protocol

import java.util.UUID

/**
 * Kind 201, one granted editor.
 *
 * The phone sends `{token, text}`. The Mac answers on the same kind with `{token, outcome}`
 * where outcome is `inserted`, `refused`, or `unknown`. The token is a single write: the Mac
 * rotates it afterwards. This side never sends that token again, and it does not treat the
 * draft as delivered until an `inserted` ack for that same send is still current.
 *
 * A token is the lowercase form of a UUID, the same check as the host's `ScopedFieldEdit`.
 */
object ScopedField {
    const val MAX_UTF8 = 8192
    const val CONTINUATION_GENERATION = 1

    const val WAITING = "Waiting for the Mac. This text is not in the app yet."
    const val REFUSED = "The Mac refused that text. It was not inserted."
    const val UNKNOWN = "The Mac couldn’t confirm insertion. Check the field before trying again."
    const val INVALID = "Use one line of text, up to 8 KB."

    enum class Outcome { INSERTED, REFUSED, UNKNOWN }

    data class Ack(val token: String, val outcome: Outcome, val nextToken: String? = null)

    /** Lowercase 8-4-4-4-12 UUID, 36 ASCII bytes. Uppercase and other shapes are not a grant. */
    fun validToken(token: String): Boolean {
        if (token.length != 36 || token.toByteArray(Charsets.UTF_8).size != 36) return false
        return try {
            UUID.fromString(token).toString() == token
        } catch (_: IllegalArgumentException) {
            false
        }
    }

    /**
     * One non-empty line, at most [MAX_UTF8] UTF-8 bytes. C0, DEL, C1, and the line and bidi
     * controls are rejected whole. Nothing is trimmed.
     */
    fun validText(text: String): Boolean {
        if (text.isEmpty() || text.length > MAX_UTF8 || !Charsets.UTF_8.newEncoder().canEncode(text)) return false
        var i = 0
        while (i < text.length) {
            val cp = Character.codePointAt(text, i)
            if (cp < 0x20 || cp in 0x7F..0x9F || cp in 0x2028..0x202E) return false
            i += Character.charCount(cp)
        }
        return text.toByteArray(Charsets.UTF_8).size <= MAX_UTF8
    }

    /** The device → host body, or null when [token] or [text] must not be sent. */
    fun request(token: String, text: String): ByteArray? {
        if (!validToken(token) || !validText(text)) return null
        return Json.bytes(linkedMapOf("token" to token, "text" to text))
    }

    fun parseRequest(payload: ByteArray): Pair<String, String>? {
        val m = Json.parseObject(payload) ?: return null
        val token = m.str("token") ?: return null
        val text = m.str("text") ?: return null
        if (!validToken(token) || !validText(text)) return null
        return token to text
    }

    /** Host → device. A missing or unexpected outcome is not an ack. */
    fun parseAck(payload: ByteArray): Ack? {
        val m = Json.parseObject(payload) ?: return null
        val token = m.str("token") ?: return null
        if (!validToken(token)) return null
        val outcome = when (m.str("outcome")) {
            "inserted" -> Outcome.INSERTED
            "refused" -> Outcome.REFUSED
            "unknown" -> Outcome.UNKNOWN
            else -> return null
        }
        val successor = m.str("nextToken")?.takeIf { outcome == Outcome.INSERTED && it != token && validToken(it) }
        return Ack(token, outcome, successor)
    }
}

/**
 * The on-device draft for one granted field.
 *
 * [observe] drops the draft when the session, token, window, scope, or lock changes, including
 * a token replaced by a different token. [submit] pins the send to the session that holds the
 * grant and leaves the text in place. [ack] applies only to that pending send. A reply after
 * a change, a revoke, or a disconnect finds nothing pending and does not mark the field delivered.
 */
class FieldComposer {
    data class Pin(val session: Long, val token: String, val windowId: Long, val launchID: String?)
    data class Pending(val session: Long, val token: String, val windowId: Long, val text: String)

    enum class AckResult { INSERTED, REFUSED, UNKNOWN }

    var text: String = ""
        private set
    var notice: String? = null
        private set
    /** True only after `inserted` for the text that was still showing. Never set before that ack. */
    var delivered: Boolean = false
        private set
    var pin: Pin? = null
        private set
    var pending: Pending? = null
        private set
    private var spentToken: String? = null
    private var nextPin: Pin? = null

    val awaitingContinuation get() = nextPin != null
    val acceptsCommit get() = pin?.let { pending == null && spentToken != it.token } == true

    /** Insert may be tapped. False while a send is waiting, after that token was used, or when the text cannot go. */
    val canSubmit: Boolean
        get() {
            return acceptsCommit && ScopedField.validText(text)
        }

    fun edit(value: String) {
        text = value
        if (pending != null) return
        delivered = false
        notice = if (value.isNotEmpty() && !ScopedField.validText(value)) ScopedField.INVALID else null
    }

    /** An adjacent successor is usable only after a matching receipt proved its field. */
    fun observe(session: Long, list: WindowList?): Boolean {
        val grant = HostScope.fieldGrant(list)
        val next = grant?.let { Pin(session, it.token, it.windowId, list?.launchID) }
        if (next == pin) return false
        val continues = next != null && next == nextPin
        nextPin = null
        pending = null
        text = ""
        notice = null
        delivered = false
        pin = next
        return continues
    }

    fun disconnect() {
        pending = null
        text = ""
        notice = null
        delivered = false
        pin = null
        spentToken = null
        nextPin = null
    }

    fun discardOutstanding() {
        pending = null
        nextPin = null
        text = ""
        delivered = false
    }

    /**
     * The kind 201 request for this draft, or null. The text stays. A second call while the first
     * is unanswered returns null, and so does another call for a token already submitted.
     */
    fun submit(session: Long): ByteArray? {
        val pin = pin ?: return null
        if (session != pin.session || pending != null || spentToken == pin.token) return null
        if (!ScopedField.validText(text)) {
            if (text.isNotEmpty()) notice = ScopedField.INVALID
            return null
        }
        val body = ScopedField.request(pin.token, text) ?: return null
        pending = Pending(session, pin.token, pin.windowId, text)
        spentToken = pin.token
        delivered = false
        notice = ScopedField.WAITING
        return body
    }

    /** The bytes never left this phone. The token can be offered again; nothing was delivered. */
    fun abandon() {
        val waiting = pending ?: return
        pending = null
        if (spentToken == waiting.token) spentToken = null
        delivered = false
        notice = if (text.isNotEmpty() && !ScopedField.validText(text)) ScopedField.INVALID else null
    }

    /**
     * Apply one host ack. Null when it is not the outstanding send: a different token, a different
     * session, or a reply that arrived after the grant changed or was revoked.
     */
    fun ack(session: Long, reply: ScopedField.Ack): AckResult? {
        val waiting = pending ?: return null
        val pin = pin ?: return null
        if (session != waiting.session || reply.token != waiting.token) return null
        if (pin.session != session || pin.token != waiting.token || pin.windowId != waiting.windowId) return null
        pending = null
        delivered = false
        return when (reply.outcome) {
            ScopedField.Outcome.INSERTED -> {
                if (!pin.launchID.isNullOrBlank()) {
                    nextPin = reply.nextToken?.takeIf { it != pin.token && ScopedField.validToken(it) }
                        ?.let { pin.copy(token = it) }
                }
                if (text == waiting.text) {
                    text = ""
                    notice = null
                    delivered = true
                } else {
                    notice = null
                }
                AckResult.INSERTED
            }
            ScopedField.Outcome.REFUSED -> {
                notice = ScopedField.REFUSED
                AckResult.REFUSED
            }
            ScopedField.Outcome.UNKNOWN -> {
                notice = ScopedField.UNKNOWN
                AckResult.UNKNOWN
            }
        }
    }
}
