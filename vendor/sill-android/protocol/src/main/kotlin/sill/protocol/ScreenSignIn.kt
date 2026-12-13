package sill.protocol

import java.nio.charset.CharacterCodingException
import java.security.MessageDigest
import java.util.ArrayDeque
import java.util.Base64

/**
 * Kind 206, in-app Mac sign-in for a paired phone whose own screen is locked.
 *
 * The hello says `screenSignIn` 1 and its extensions only on a pinned connection.
 * The host may then put a lowercase UUID in `WindowList.screenSignIn`.
 * The phone offers Unlock only for that token, on that live
 * session, while the list still says the Mac is locked and someone is at its console.
 *
 * The body is one op byte, 36 ASCII bytes of that UUID, then the op's data. READY may carry
 * a short UTF-8 account name for the sign-in form. DATA is an opaque Apple account sign-in
 * stream. An explicit interactive OPEN authorizes a bounded JPEG view and validated pointer
 * or keyboard events for that attempt. The window list's lock flag is the only unlock.
 * Negotiated OPEN [2] also consents to an idle handoff after unlock. HANDOFF closes the
 * portal, and its original foreground owner can only RENEW or RELEASE the idle connection.
 *
 * One DATA chunk is outstanding in each direction. A host chunk is acknowledged only after the
 * local page has accepted it. Sends wait for that direction's ACK, and the waiting queue is
 * bounded. Nothing is retried or opened again by itself.
 */
object ScreenSignIn {
    const val GENERATION = 1
    const val ACCOUNT_GENERATION = 1
    const val DISPLAY_GENERATION = 1
    const val FEEDBACK_GENERATION = 1
    const val HANDOFF_GENERATION = 1
    const val OPEN_HANDOFF = 2

    const val OPEN = 1
    const val READY = 2
    const val DATA = 3
    const val CLOSE = 4
    const val ERROR = 5
    const val ACK = 6
    const val PICTURE = 7
    const val INTERACTION = 8
    const val HANDOFF = 9
    const val RELEASE = 10
    const val RENEW = 11

    const val MAX_DATA = 65536
    const val MAX_PICTURE = 262_144
    const val MAX_PAYLOAD = 37 + MAX_PICTURE
    private const val MAX_ACCOUNT_BYTES = 63
    const val QUEUE_LIMIT = 4
    const val PAGE_WAIT_MS = 20_000L
    const val READY_WAIT_MS = 20_000L
    const val ACCEPT_WAIT_MS = 10_000L
    const val DISPLAY_WAIT_MS = 120_000L
    internal const val HANDOFF_WAIT_MS = 3_000L
    internal const val HANDOFF_RENEW_MS = 5_000L
    private const val MAX_INPUT_PAIRS = 128
    private const val MAX_INPUT_BATCH = 16 * MAX_INPUT_PAIRS
    internal const val MAX_QUEUED_INPUT_PAIRS = 256
    // At most 80 events/s, leaving headroom under the host's 120 events/s guard.
    const val INPUT_PAIR_INTERVAL_MS = 25L

    const val UNAVAILABLE = "unavailable"
    const val BUSY = "busy"
    const val TIMEOUT = "timeout"
    const val DENIED = "denied"
    const val CLOSED = "closed"
    const val LOCKED = "locked"
    private const val WAITING = "waiting"

    const val UNLOCK = "Unlock Mac…"
    const val LOCKED_COPY = "Apple accepted your password. Unlock your Mac at its Lock Screen to continue."
    const val DENIED_COPY = "The Mac didn’t accept that sign-in."
    const val UNAVAILABLE_COPY = "Screen Sharing is turned off on your Mac."
    const val BUSY_COPY = "Your Mac is busy with another sign-in."
    const val TIMEOUT_COPY = "The Mac didn’t finish sign-in."
    const val CLOSED_COPY = "Sign-in closed."
    const val MISSING_PAGE = "Sign-in isn’t on this phone."

    enum class Failure(val copy: String) {
        PROTOCOL("Mac sign-in couldn’t finish. Try again or unlock your Mac in person."),
        BRIDGE_CAPACITY("Sign-in couldn’t keep up. Reopen it and enter fewer characters at a time."),
        PICTURE("The Mac Lock Screen image couldn’t be shown. Try again or unlock your Mac in person."),
        WRITER_CAPACITY("The connection couldn’t keep up with sign-in. Try again when the connection is stable."),
    }

    enum class Feedback(val wire: String, val copy: String) {
        COOLDOWN("cooldown", "Wait a moment for another sign-in attempt."),
        BUSY("busy", "Another device is signing in to this Mac. Try again after it finishes."),
        LIMIT("limit", "Sign-in attempt limit reached. Unlock your Mac in person."),
    }

    enum class WriteResult { QUEUED, STALE_SCOPE, WRITER_CAPACITY }

    /** One packaged page, plus its notice file. Neither is loaded from a server. */
    const val ASSET_PATH = "signin/index.html"
    const val NOTICE_ASSET = "signin/THIRD_PARTY_NOTICES.txt"
    const val PAGE_URL = "https://appassets.androidplatform.net/assets/signin/index.html"
    const val NOTICE_URL = "https://appassets.androidplatform.net/assets/signin/THIRD_PARTY_NOTICES.txt"
    const val PAGE_SHA256 = "3b2a5143cf8771ee91e6baa50075ab69039e34e2f56c23457269244140720aae"

    val HOST_ERRORS = setOf(UNAVAILABLE, BUSY, TIMEOUT, DENIED, CLOSED, LOCKED)

    const val MAX_JS_CHARS = 96_000

    fun validToken(token: String): Boolean = ScopedField.validToken(token)

    class Frame(val op: Int, val token: String, val data: ByteArray, val accountName: String? = null)

    /**
     * The current offer, or null. [paired] is a pinned session hello. [live] is that same
     * connection, still up. An off-console list is someone else's screen and is not an offer.
     */
    fun offer(list: WindowList?, paired: Boolean, live: Boolean): String? {
        if (!paired || !live || list == null) return null
        if (list.locked != true || list.offConsole == true) return null
        val token = list.screenSignIn ?: return null
        if (!validToken(token)) return null
        return token
    }

    fun allowsDisplay(list: WindowList?): Boolean = list?.screenSignInDisplay == DISPLAY_GENERATION &&
        list.scopedWindow == true && list.active == Source.None && list.windowPicker == null

    fun allowsHandoff(list: WindowList?): Boolean = list?.screenSignInHandoff == HANDOFF_GENERATION &&
        list.launchID != null && offer(list, paired = true, live = true) != null && allowsDisplay(list)

    internal fun matchesHandoffScope(list: WindowList?, launchID: String?, token: String, unlocked: Boolean): Boolean {
        if (launchID == null || list?.launchID != launchID || list.offConsole == true || list.scopedWindow != true ||
            (list.active != Source.None && list.active !is Source.Window)) return false
        return list.locked != true || (!unlocked && list.active == Source.None && list.windowPicker == null &&
            (list.screenSignIn == null || list.screenSignIn == token))
    }

    fun notice(code: String?): String? = when (code) {
        LOCKED -> LOCKED_COPY
        DENIED -> DENIED_COPY
        UNAVAILABLE -> UNAVAILABLE_COPY
        BUSY -> BUSY_COPY
        TIMEOUT -> TIMEOUT_COPY
        CLOSED -> CLOSED_COPY
        WAITING -> "Waiting for your Mac to unlock…"
        else -> null
    }

    internal fun waitingCode(interactive: Boolean): String = if (interactive) WAITING else CLOSED

    fun encode(op: Int, token: String, data: ByteArray = ByteArray(0)): ByteArray? {
        if (!validToken(token) || !validBody(op, data)) return null
        val out = ByteArray(1 + 36 + data.size)
        out[0] = op.toByte()
        token.toByteArray(Charsets.US_ASCII).copyInto(out, 1)
        if (data.isNotEmpty()) data.copyInto(out, 37)
        return out
    }

    fun parse(payload: ByteArray): Frame? {
        if (payload.size !in 37..MAX_PAYLOAD) return null
        val op = payload[0].toInt() and 0xFF
        val token = payload.copyOfRange(1, 37).toString(Charsets.US_ASCII)
        val data = payload.copyOfRange(37, payload.size)
        if (!validToken(token)) return null
        if (op == READY && data.isNotEmpty()) {
            return Frame(op, token, data, accountName(data) ?: return null)
        }
        return if (validBody(op, data)) Frame(op, token, data) else null
    }

    /** A page message. Unknown types and oversized bodies are ignored by returning null. */
    fun parseJs(text: String): Js? {
        if (text.length > MAX_JS_CHARS) return null
        val map = Json.parseObject(text.toByteArray(Charsets.UTF_8)) ?: return null
        val type = map.str("type") ?: return null
        if (type != "ready" && type != "send" && type != "inputBatch" && type != "close" && type != "error") return null
        if ("data" in map && map["data"] !is String?) return null
        if ("code" in map && map["code"] !is String?) return null
        return Js(type, map.str("data"), map.str("code"))
    }

    fun pageMatches(bytes: ByteArray): Boolean = sha256(bytes) == PAGE_SHA256

    fun sha256(bytes: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(bytes)
        val hex = "0123456789abcdef"
        val out = CharArray(digest.size * 2)
        for (i in digest.indices) {
            val v = digest[i].toInt() and 0xFF
            out[i * 2] = hex[v ushr 4]
            out[i * 2 + 1] = hex[v and 0x0F]
        }
        return String(out)
    }

    fun encodeBase64(data: ByteArray): String = Base64.getEncoder().encodeToString(data)

    fun decodeBase64(text: String, maxBytes: Int = MAX_DATA): ByteArray? {
        val limit = ((maxBytes + 2) / 3) * 4
        if (text.isEmpty() || text.length > limit) return null
        for (c in text) {
            val ok = c in 'A'..'Z' || c in 'a'..'z' || c in '0'..'9' || c == '+' || c == '/' || c == '='
            if (!ok) return null
        }
        val raw = try {
            Base64.getDecoder().decode(text)
        } catch (_: IllegalArgumentException) {
            return null
        }
        if (raw.isEmpty() || raw.size > maxBytes) return null
        return raw
    }

    private fun validError(data: ByteArray): Boolean {
        if (data.isEmpty() || data.size > 16) return false
        if (data.any { it < 0x20 || it > 0x7e }) return false
        return data.toString(Charsets.US_ASCII) in HOST_ERRORS
    }

    private fun validBody(op: Int, data: ByteArray): Boolean = when (op) {
        OPEN -> data.isEmpty() || (data.size == 1 &&
            (data[0] == DISPLAY_GENERATION.toByte() || data[0] == OPEN_HANDOFF.toByte()))
        CLOSE, ACK, HANDOFF, RELEASE, RENEW -> data.isEmpty()
        READY -> data.isEmpty() || accountName(data) != null
        DATA -> data.size in 1..MAX_DATA
        ERROR -> validError(data)
        PICTURE -> data.size in 4..MAX_PICTURE && data[0] == 0xff.toByte() &&
            data[1] == 0xd8.toByte() && data[data.lastIndex - 1] == 0xff.toByte() && data.last() == 0xd9.toByte()
        INTERACTION -> validInteraction(data)
        else -> false
    }

    private fun validInteraction(data: ByteArray): Boolean = when (data.firstOrNull()?.toInt()) {
        5 -> data.size == 6 && data[1].toInt() in 0..1
        4 -> data.size == 8 && data[1].toInt() in 0..1 && data[2] == 0.toByte() &&
            data[3] == 0.toByte() && validKeysym(data)
        else -> false
    }

    /** Local WebView packets. The host still receives individual INTERACTION frames. */
    internal fun inputPairs(base64: String?): List<Pair<ByteArray, ByteArray>>? {
        val raw = base64?.let { decodeBase64(it, MAX_INPUT_BATCH) } ?: return null
        val size = when (raw[0].toInt()) {
            4 -> 8
            5 -> 6
            else -> return null
        }
        if (raw.size % (2 * size) != 0 || (size == 6 && raw.size != 12)) return null
        // Validate the whole batch before putting any of it in the send queue.
        val pairs = mutableListOf<Pair<ByteArray, ByteArray>>()
        for (offset in raw.indices step 2 * size) {
            val down = raw.copyOfRange(offset, offset + size)
            val up = raw.copyOfRange(offset + size, offset + 2 * size)
            if (!validInteractionPair(down, up)) return null
            pairs.add(down to up)
        }
        return pairs
    }

    internal fun validInteractionPair(down: ByteArray, up: ByteArray): Boolean =
        validInteraction(down) && validInteraction(up) && down.size == up.size &&
            down[0] == up[0] && down[1].toInt() == 1 && up[1].toInt() == 0 &&
            (2 until down.size).all { down[it] == up[it] }

    private fun validKeysym(data: ByteArray): Boolean {
        val key = ((data[4].toInt() and 0xff) shl 24) or ((data[5].toInt() and 0xff) shl 16) or
            ((data[6].toInt() and 0xff) shl 8) or (data[7].toInt() and 0xff)
        return when (key) {
            in 0x20..0x7e, in 0xa0..0xff, 0xff08, 0xff09, 0xff0d, 0xff1b, 0xffff,
            in 0xff50..0xff58, 0xff8d, 0xffe1, 0xffe2 -> true
            in 0x01000100..0x0110ffff -> key !in 0x0100d800..0x0100dfff
            else -> false
        }
    }

    private fun accountName(data: ByteArray): String? {
        if (data.size !in 1..MAX_ACCOUNT_BYTES) return null
        val name = try {
            data.decodeToString(throwOnInvalidSequence = true)
        } catch (_: CharacterCodingException) {
            return null
        }
        return name.takeUnless { it.any { char -> char.isISOControl() } }
    }

    class Js(val type: String, val data: String?, val code: String?)
}

/**
 * One sign-in attempt on the phone. Call it from one thread.
 * A finished attempt never opens itself again. The same UUID cannot be offered twice.
 */
class ScreenSignInLink {
    enum class Cause { FOREGROUND, DISCONNECT, CANCEL, TIMEOUT }

    class Move(
        val writes: List<ByteArray> = emptyList(),
        val accountName: String? = null,
        val interactive: Boolean = false,
        val deliver: String? = null,
        val picture: String? = null,
        val sent: Boolean = false,
        val acceptedPicture: Boolean = false,
        val closed: String? = null,
        val showPage: Boolean = false,
        val hidePage: Boolean = false,
        val clearNotice: Boolean = false,
        val failure: ScreenSignIn.Failure? = null,
    )

    var notice: String? = null
        private set

    var generation: Int = 0
        private set

    val busy: Boolean get() = phase != Phase.IDLE
    val portalOpen: Boolean get() = pageShown

    private enum class Phase { IDLE, PAGE, OPENING, APPLYING_ACCOUNT, OPEN, AWAITING_HANDOFF, RETAINED }

    private var phase = Phase.IDLE
    private var token: String? = null
    private var launchID: String? = null
    private var noticeLaunchID: String? = null
    private var preserveNoticeWhileLocked = false
    private var spent: String? = null
    private var sentOpen = false
    private var interactive = false
    private var handoffRequested = false
    private var confirmedUnlocked = false
    private var handoffUntil = 0L
    private var nextRenewAt = 0L
    private var displayAt: Long? = null
    private var pageShown = false
    private var inFlight = false
    private var inboundOp: Int? = null
    private var pendingInbound: ScreenSignIn.Frame? = null
    private var pageAt = 0L
    private var openAt = 0L
    private var inboundAt = 0L
    private val queue = ArrayDeque<ByteArray>()
    private val inputQueue = ArrayDeque<Pair<ByteArray, ByteArray>>()
    private var writingInput = false
    private var inputRevoked = false
    private var nextInputAt = 0L

    fun offered(list: WindowList?, paired: Boolean, live: Boolean): String? {
        if (phase != Phase.IDLE) return null
        val token = ScreenSignIn.offer(list, paired, live) ?: return null
        if (token == spent) return null
        return token
    }

    fun interactiveOffered(list: WindowList?, paired: Boolean, live: Boolean): Boolean =
        offered(list, paired, live) != null && ScreenSignIn.allowsDisplay(list)

    fun handoffOffered(list: WindowList?, paired: Boolean, live: Boolean): Boolean =
        offered(list, paired, live) != null && ScreenSignIn.allowsHandoff(list)

    fun feedback(list: WindowList?, paired: Boolean, live: Boolean): String? =
        list?.screenSignInStatus?.copy?.takeIf {
            !busy && paired && live && list.locked == true && list.offConsole != true && offered(list, paired, live) == null
        }

    fun begin(list: WindowList?, paired: Boolean, live: Boolean, now: Long): Move {
        if (phase != Phase.IDLE) return Move()
        val token = offered(list, paired, live) ?: return Move()
        this.token = token
        launchID = list?.launchID
        interactive = ScreenSignIn.allowsDisplay(list)
        handoffRequested = ScreenSignIn.allowsHandoff(list)
        phase = Phase.PAGE
        pageAt = now
        pageShown = true
        sentOpen = false
        inFlight = false
        inboundOp = null
        queue.clear()
        notice = null
        noticeLaunchID = null
        preserveNoticeWhileLocked = false
        return Move(showPage = true, clearNotice = true)
    }

    /** The page file is missing. Nothing was sent, so the same offer can be tapped again. */
    fun cancelUnsent(text: String): Move {
        if (phase != Phase.PAGE || sentOpen) return Move()
        phase = Phase.IDLE
        token = null
        launchID = null
        interactive = false
        handoffRequested = false
        pageShown = false
        generation += 1
        notice = text
        return Move(hidePage = true)
    }

    fun onJs(text: String, now: Long): Move {
        val message = ScreenSignIn.parseJs(text) ?: return reject(ScreenSignIn.Failure.PROTOCOL)
        return when (message.type) {
            "ready" -> onReadyFromPage(now)
            "send" -> onSend(message.data)
            "inputBatch" -> onInput(message.data)
            "close" -> if (busy) finish(null, sentOpen) else Move()
            "error" -> when (message.code) {
                "bridgeOverload" -> reject(ScreenSignIn.Failure.BRIDGE_CAPACITY)
                "authenticationFailed" -> finish(ScreenSignIn.DENIED, sentOpen)
                in ScreenSignIn.HOST_ERRORS -> finish(message.code, sentOpen)
                else -> reject(ScreenSignIn.Failure.PROTOCOL)
            }
            else -> Move()
        }
    }

    fun onWire(payload: ByteArray, now: Long): Move {
        val frame = ScreenSignIn.parse(payload)
        if (frame == null) return reject(ScreenSignIn.Failure.PROTOCOL)
        if (!busy || frame.token != token) return Move()
        if (phase == Phase.RETAINED) {
            return when (frame.op) {
                ScreenSignIn.CLOSE, ScreenSignIn.ERROR -> finish(null, false)
                else -> reject(ScreenSignIn.Failure.PROTOCOL)
            }
        }
        if (phase == Phase.AWAITING_HANDOFF && frame.op in listOf(ScreenSignIn.ACK, ScreenSignIn.DATA, ScreenSignIn.PICTURE)) {
            return Move()
        }
        return when (frame.op) {
            ScreenSignIn.READY -> onHostReady(frame)
            ScreenSignIn.DATA, ScreenSignIn.PICTURE -> onHostChunk(frame, now)
            ScreenSignIn.ACK -> onHostAck()
            ScreenSignIn.CLOSE -> finish(
                ScreenSignIn.waitingCode(interactive), false, keepNotice = interactive,
                pageCode = ScreenSignIn.CLOSED,
            )
            ScreenSignIn.ERROR -> onHostError(frame)
            ScreenSignIn.HANDOFF -> onHandoff(frame.token, now)
            else -> reject(ScreenSignIn.Failure.PROTOCOL)
        }
    }

    /** The trusted page must accept the account name before it can receive authentication bytes. */
    fun accountAccepted(gen: Int, ok: Boolean): Move {
        if (gen != generation || phase != Phase.APPLYING_ACCOUNT) return Move()
        if (!ok) return reject(ScreenSignIn.Failure.PROTOCOL)
        phase = Phase.OPEN
        val chunk = pendingInbound
        pendingInbound = null
        return flush(chunk)
    }

    /** [gen] is the generation captured when the page was given the chunk. */
    fun viewerAccepted(gen: Int, ok: Boolean, now: Long): Move {
        val op = inboundOp ?: return Move()
        if (gen != generation || phase != Phase.OPEN) return Move()
        if (!ok) return reject(if (op == ScreenSignIn.PICTURE) ScreenSignIn.Failure.PICTURE else ScreenSignIn.Failure.PROTOCOL)
        if (op == ScreenSignIn.PICTURE && displayAt == null) displayAt = now
        inboundOp = null
        val body = ScreenSignIn.encode(ScreenSignIn.ACK, token ?: return finish(ScreenSignIn.CLOSED, false))
            ?: return finish(ScreenSignIn.CLOSED, false)
        return Move(writes = listOf(body), acceptedPicture = op == ScreenSignIn.PICTURE)
    }

    fun clear(cause: Cause, now: Long): Move {
        if (!busy) return Move()
        val tell = sentOpen && (cause != Cause.DISCONNECT || handoffRequested)
        val code = if (cause == Cause.TIMEOUT) ScreenSignIn.TIMEOUT else null
        return finish(code, tell)
    }

    fun onList(list: WindowList?, paired: Boolean, live: Boolean, now: Long): Move {
        if (!busy) {
            if (notice != null) {
                if (paired && live && list?.locked == true && list.offConsole != true &&
                    list.launchID == noticeLaunchID && (preserveNoticeWhileLocked ||
                        ScreenSignIn.offer(list, paired, live).let { it == null || it == spent })) return Move()
                notice = null
                noticeLaunchID = null
                preserveNoticeWhileLocked = false
                return Move(clearNotice = true)
            }
            return Move()
        }
        if (!live || !paired || list == null) return finish(null, handoffRequested)
        // The unlocked list can lead or follow HANDOFF. Neither order lets the page survive it.
        if (handoffRequested && (displayAt != null || phase == Phase.AWAITING_HANDOFF || phase == Phase.RETAINED)) {
            val token = checkNotNull(token)
            if (!ScreenSignIn.matchesHandoffScope(list, launchID, token, confirmedUnlocked)) return finish(null, true)
            if (list.locked != true) confirmedUnlocked = true
            if (phase == Phase.RETAINED || phase == Phase.AWAITING_HANDOFF) return tick(now)
            if (confirmedUnlocked || list.screenSignIn == null) {
                phase = Phase.AWAITING_HANDOFF
                handoffUntil = now + ScreenSignIn.HANDOFF_WAIT_MS
                discardPortal()
                return Move(hidePage = true, closed = ScreenSignIn.CLOSED)
            }
        }
        if (list.locked != true || list.offConsole == true || list.launchID != launchID || list.screenSignIn != token) {
            return finish(null, sentOpen)
        }
        if (interactive && !ScreenSignIn.allowsDisplay(list)) return finish(null, sentOpen)
        return Move()
    }

    fun reject(failure: ScreenSignIn.Failure): Move = finish(ScreenSignIn.CLOSED, sentOpen, failure)

    /** The writer rejected this move. Never queue the failed write again. */
    fun writeRejected(result: ScreenSignIn.WriteResult): Move = when (result) {
        ScreenSignIn.WriteResult.QUEUED -> Move()
        ScreenSignIn.WriteResult.STALE_SCOPE -> finish(null, handoffRequested)
        ScreenSignIn.WriteResult.WRITER_CAPACITY ->
            finish(ScreenSignIn.CLOSED, sentOpen, ScreenSignIn.Failure.WRITER_CAPACITY)
    }

    fun inputDelay(now: Long): Long? =
        if (writingInput || inputQueue.isEmpty()) null else (nextInputAt - now).coerceAtLeast(0)

    fun takeInput(now: Long): List<ByteArray>? {
        val token = token ?: return null
        if (inputDelay(now) != 0L) return null
        val (down, up) = inputQueue.removeFirst()
        writingInput = true
        return listOf(
            checkNotNull(ScreenSignIn.encode(ScreenSignIn.INTERACTION, token, down)),
            checkNotNull(ScreenSignIn.encode(ScreenSignIn.INTERACTION, token, up)),
        )
    }

    fun inputWritten(gen: Int, now: Long) {
        if (gen != generation || !writingInput) return
        writingInput = false
        nextInputAt = now + ScreenSignIn.INPUT_PAIR_INTERVAL_MS
    }

    /** The reader may have revoked the write scope before its terminal frame reaches the UI. */
    fun revokeInput(gen: Int) {
        if (gen != generation) return
        inputQueue.clear()
        writingInput = false
        inputRevoked = true
    }

    fun tick(now: Long): Move = when {
        phase == Phase.AWAITING_HANDOFF && now >= handoffUntil -> finish(null, true)
        phase == Phase.RETAINED && !confirmedUnlocked && now >= handoffUntil -> finish(null, true)
        phase == Phase.RETAINED && now >= nextRenewAt -> renew(checkNotNull(token), now)
        phase == Phase.PAGE && now - pageAt >= ScreenSignIn.PAGE_WAIT_MS -> finish(ScreenSignIn.TIMEOUT, false)
        (phase == Phase.OPENING || phase == Phase.APPLYING_ACCOUNT) &&
            now - openAt >= ScreenSignIn.READY_WAIT_MS -> finish(ScreenSignIn.TIMEOUT, true)
        inboundOp != null && now - inboundAt >= ScreenSignIn.ACCEPT_WAIT_MS -> finish(ScreenSignIn.TIMEOUT, true)
        displayAt?.let { now - it >= ScreenSignIn.DISPLAY_WAIT_MS } == true -> finish(ScreenSignIn.TIMEOUT, true)
        else -> Move()
    }

    private fun onReadyFromPage(now: Long): Move {
        if (phase != Phase.PAGE) return Move()
        val token = token ?: return finish(ScreenSignIn.CLOSED, false)
        val mode = when {
            handoffRequested -> byteArrayOf(ScreenSignIn.OPEN_HANDOFF.toByte())
            interactive -> byteArrayOf(ScreenSignIn.DISPLAY_GENERATION.toByte())
            else -> ByteArray(0)
        }
        val body = ScreenSignIn.encode(ScreenSignIn.OPEN, token, mode) ?: return finish(ScreenSignIn.CLOSED, false)
        phase = Phase.OPENING
        openAt = now
        sentOpen = true
        return Move(writes = listOf(body))
    }

    private fun onSend(data: String?): Move {
        if (phase != Phase.OPENING && phase != Phase.APPLYING_ACCOUNT && phase != Phase.OPEN) return Move()
        val raw = data?.let(ScreenSignIn::decodeBase64) ?: return reject(ScreenSignIn.Failure.PROTOCOL)
        if (inFlight || phase != Phase.OPEN) {
            if (queue.size >= ScreenSignIn.QUEUE_LIMIT) return finish(ScreenSignIn.CLOSED, true)
            queue.addLast(raw)
            return Move()
        }
        return push(raw)
    }

    private fun onHostReady(frame: ScreenSignIn.Frame): Move {
        if (phase != Phase.OPENING) return reject(ScreenSignIn.Failure.PROTOCOL)
        val name = frame.accountName
        if (name != null) {
            phase = Phase.APPLYING_ACCOUNT
            return Move(accountName = name, interactive = interactive)
        }
        if (interactive) return reject(ScreenSignIn.Failure.PROTOCOL)
        phase = Phase.OPEN
        return flush()
    }

    private fun onHostChunk(frame: ScreenSignIn.Frame, now: Long): Move {
        if ((phase != Phase.OPEN && phase != Phase.APPLYING_ACCOUNT) || inboundOp != null ||
            (frame.op == ScreenSignIn.PICTURE && (!interactive || phase != Phase.OPEN))) {
            return reject(ScreenSignIn.Failure.PROTOCOL)
        }
        inboundOp = frame.op
        inboundAt = now
        if (phase == Phase.APPLYING_ACCOUNT) {
            pendingInbound = frame
            return Move()
        }
        return deliver(frame)
    }

    private fun onInput(data: String?): Move {
        if (phase != Phase.OPEN || !interactive || displayAt == null || inputRevoked) return Move()
        val pairs = ScreenSignIn.inputPairs(data) ?: return reject(ScreenSignIn.Failure.PROTOCOL)
        if (inputQueue.size + pairs.size > ScreenSignIn.MAX_QUEUED_INPUT_PAIRS) {
            return reject(ScreenSignIn.Failure.BRIDGE_CAPACITY)
        }
        inputQueue.addAll(pairs)
        return Move()
    }

    private fun onHostAck(): Move {
        if (phase != Phase.OPEN || !inFlight) return reject(ScreenSignIn.Failure.PROTOCOL)
        inFlight = false
        val next = queue.pollFirst() ?: return Move(sent = true)
        val move = push(next)
        if (move.hidePage || move.closed != null) return move
        return Move(writes = move.writes, sent = true)
    }

    private fun onHostError(frame: ScreenSignIn.Frame): Move {
        val code = frame.data.toString(Charsets.US_ASCII)
        if (code !in ScreenSignIn.HOST_ERRORS) return finish(ScreenSignIn.CLOSED, false)
        return finish(code, false)
    }

    private fun onHandoff(token: String, now: Long): Move {
        val awaiting = phase == Phase.AWAITING_HANDOFF
        if (!handoffRequested || (!awaiting && (phase != Phase.OPEN || displayAt == null))) {
            return reject(ScreenSignIn.Failure.PROTOCOL)
        }
        if (awaiting && now >= handoffUntil) return finish(null, true)
        if (!awaiting) handoffUntil = now + ScreenSignIn.HANDOFF_WAIT_MS
        val shown = pageShown
        phase = Phase.RETAINED
        discardPortal()
        val move = renew(token, now)
        return Move(writes = move.writes, hidePage = shown, closed = ScreenSignIn.CLOSED.takeIf { shown })
    }

    private fun renew(token: String, now: Long): Move {
        nextRenewAt = now + ScreenSignIn.HANDOFF_RENEW_MS
        return Move(writes = listOf(checkNotNull(ScreenSignIn.encode(ScreenSignIn.RENEW, token))))
    }

    private fun flush(frame: ScreenSignIn.Frame? = null): Move {
        val next = queue.pollFirst() ?: return deliver(frame)
        val move = push(next)
        if (move.hidePage) return move
        return deliver(frame, move.writes)
    }

    private fun deliver(frame: ScreenSignIn.Frame?, writes: List<ByteArray> = emptyList()): Move {
        val chunk = frame?.let { ScreenSignIn.encodeBase64(it.data) }
        return if (frame?.op == ScreenSignIn.PICTURE) Move(writes = writes, picture = chunk)
        else Move(writes = writes, deliver = chunk)
    }

    private fun push(raw: ByteArray): Move {
        val token = token ?: return finish(ScreenSignIn.CLOSED, false)
        val body = ScreenSignIn.encode(ScreenSignIn.DATA, token, raw) ?: return finish(ScreenSignIn.CLOSED, false)
        inFlight = true
        return Move(writes = listOf(body))
    }

    private fun finish(
        code: String?,
        tellHost: Boolean,
        failure: ScreenSignIn.Failure? = null,
        keepNotice: Boolean = failure != null || code == ScreenSignIn.LOCKED,
        pageCode: String = code ?: ScreenSignIn.CLOSED,
    ): Move {
        if (phase == Phase.IDLE) return Move()
        val token = token
        val shown = pageShown
        val closeHost = tellHost && sentOpen && token != null
        if (sentOpen && token != null) spent = token
        val stopOp = if (handoffRequested) ScreenSignIn.RELEASE else ScreenSignIn.CLOSE
        phase = Phase.IDLE
        this.token = null
        noticeLaunchID = launchID
        preserveNoticeWhileLocked = keepNotice
        launchID = null
        sentOpen = false
        interactive = false
        handoffRequested = false
        confirmedUnlocked = false
        handoffUntil = 0L
        nextRenewAt = 0L
        discardPortal()
        notice = failure?.copy ?: ScreenSignIn.notice(code)
        val writes = if (closeHost) listOf(checkNotNull(ScreenSignIn.encode(stopOp, token))) else emptyList()
        return Move(
            writes = writes,
            closed = if (shown) pageCode else null,
            hidePage = shown,
            clearNotice = code == null,
            failure = failure,
        )
    }

    private fun discardPortal() {
        displayAt = null
        pageShown = false
        inFlight = false
        inboundOp = null
        pendingInbound = null
        queue.clear()
        inputQueue.clear()
        writingInput = false
        inputRevoked = false
        nextInputAt = 0L
        generation += 1
    }
}
