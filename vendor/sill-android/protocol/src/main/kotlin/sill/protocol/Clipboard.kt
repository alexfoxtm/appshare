package sill.protocol

/**
 * Kind 32, both ways, in the shape of StreamProtocol's Clipboard (every field optional, `{}` is a
 * subscription, `stop` wins). Device-side rules follow ClipboardPolicy: opt-in, text only, 256 KB,
 * the Mac's echo of what this device just sent is not written back.
 *
 * State here is the session's. The caller drops the object when the connection ends. Nothing is
 * written to disk.
 */
data class ClipMessage(val text: String?, val stop: Boolean)

object ClipboardWire {
    const val MAX_TEXT_BYTES = 256 * 1024
    const val MAX_PAYLOAD = 1 shl 20
    const val GENERATION = 1
    const val PER_SECOND = 4
    const val RECEIPT_BYTES = 16
    /** How long after a receipt ⌘V waits, so the Mac has finished writing its pasteboard. */
    const val PASTE_DELAY_S = 0.05

    fun hostTakes(level: Int?) = (level ?: 0) >= GENERATION

    fun subscription(): ByteArray = Json.bytes(emptyMap<String, Any?>())

    fun stop(): ByteArray = Json.bytes(mapOf("stop" to true))

    /** Kind 32 that sets the Mac's clipboard, or null when the text must not be sent. */
    fun textPayload(text: String): ByteArray? {
        if (text.isEmpty()) return null
        if (text.toByteArray(Charsets.UTF_8).size > MAX_TEXT_BYTES) return null
        val bytes = Json.bytes(mapOf("text" to text))
        if (bytes.isEmpty() || bytes.size > MAX_PAYLOAD) return null
        return bytes
    }

    fun parse(payload: ByteArray): ClipMessage? {
        val m = Json.parseObject(payload) ?: return null
        return ClipMessage(m.str("text"), m.bool("stop") == true)
    }

    fun receiptWait(worstRttMs: Int): Double = maxOf(4.0, 4.0 * worstRttMs / 1000.0)

    /**
     * Words for the switch. A scoped share that omitted `clipboard` is this window, not the Mac's
     * pasteboard. A stock host that advertises generation 1 is the Mac.
     */
    fun shareLabel(scoped: Boolean, hostLevel: Int?): String = when {
        scoped && !hostTakes(hostLevel) -> "Clipboard isn't shared for this window"
        scoped -> "Share this Mac's clipboard"
        !hostTakes(hostLevel) -> "This Mac is not sharing the clipboard"
        else -> "Share clipboard with the Mac"
    }
}

enum class ClipboardSend { SUBSCRIBE, STOP, NONE }

sealed class PasteResult {
    data class Send(val payload: ByteArray, val receipt: ByteArray) : PasteResult()
    object OptIn : PasteResult()
    object Unavailable : PasteResult()
    object Empty : PasteResult()
    object TooLong : PasteResult()
    object Rate : PasteResult()
}

/**
 * One connection's clipboard. [share] starts false: nothing is subscribed and nothing is read
 * until the person turns sharing on. A Paste is still the person's own tap after that.
 */
class ClipboardClient {
    var share: Boolean = false
    var pasteRightAway: Boolean = true
    var streaming: Boolean = false
    var subscribed: Boolean = false
        private set
    var hostLevel: Int? = null
        private set

    private data class Sent(val text: String, val stamp: Long?)

    private var lastSent: Sent? = null
    private val arrivals = ArrayList<Double>()
    private var receipt: ByteArray? = null
    private var receiptAt = 0.0

    fun reset() {
        share = false
        disconnect()
    }

    /** Forget the connection's subscription without sending (the session is gone). */
    fun disconnect() {
        subscribed = false
        hostLevel = null
        lastSent = null
        arrivals.clear()
        receipt = null
        streaming = false
    }

    /**
     * The window list's `clipboard` generation changed, or sharing was toggled.
     * Returns the kind 32 to send, or null.
     */
    fun onList(level: Int?, now: Double): ByteArray? {
        hostLevel = level
        if (!ClipboardWire.hostTakes(level)) {
            subscribed = false
            receipt = null
            return null
        }
        if (share && !subscribed) {
            if (!admit(now)) return null
            subscribed = true
            return ClipboardWire.subscription()
        }
        if (!share && subscribed) {
            subscribed = false
            receipt = null
            return ClipboardWire.stop()
        }
        return null
    }

    fun setShare(on: Boolean, now: Double): ByteArray? {
        share = on
        return onList(hostLevel, now)
    }

    /**
     * The person tapped Paste. [text] is what they already read from this device; this method
     * does not read a pasteboard. [receiptToken] is 16 bytes the caller then pings. [clipStamp]
     * is the device clipboard's change stamp at that read, when the caller knows one.
     */
    fun paste(text: String, now: Double, receiptToken: ByteArray, clipStamp: Long? = null): PasteResult {
        if (!share) return PasteResult.OptIn
        if (!ClipboardWire.hostTakes(hostLevel)) return PasteResult.Unavailable
        if (text.isEmpty()) return PasteResult.Empty
        val payload = ClipboardWire.textPayload(text) ?: return PasteResult.TooLong
        if (!admit(now)) return PasteResult.Rate
        lastSent = Sent(text, clipStamp)
        subscribed = true
        if (receiptToken.size == ClipboardWire.RECEIPT_BYTES) {
            receipt = receiptToken.copyOf()
            receiptAt = now
        }
        return PasteResult.Send(payload, receiptToken.copyOf())
    }

    /**
     * Text from the Mac to write on this device, or null. The echo of [paste] is null only while
     * it still matches what this device sent and the device clipboard has not changed since
     * ([clipStamp] equal to the stamp [paste] recorded). Once the clipboard's stamp moves, or when
     * either stamp is unknown, the same text is written: the person copied something else and
     * meant to have this one. A match is not forgotten.
     */
    fun incoming(payload: ByteArray, clipStamp: Long? = null): String? {
        if (!share || !ClipboardWire.hostTakes(hostLevel)) return null
        val clip = ClipboardWire.parse(payload) ?: return null
        if (clip.stop) return null
        val text = clip.text ?: return null
        if (text.isEmpty() || text.toByteArray(Charsets.UTF_8).size > ClipboardWire.MAX_TEXT_BYTES) return null
        val sent = lastSent
        if (sent != null && sent.text == text && sent.stamp != null && sent.stamp == clipStamp) return null
        return text
    }

    /**
     * A pong. True when it is this Paste's receipt and ⌘V should follow
     * ([ClipboardWire.PASTE_DELAY_S] later). A late receipt still counts as delivered; ⌘V does not go.
     */
    fun onPong(pong: ByteArray, now: Double, worstRttMs: Int): Boolean {
        val token = receipt ?: return false
        if (!pong.contentEquals(token)) return false
        val late = now - receiptAt > ClipboardWire.receiptWait(worstRttMs)
        receipt = null
        return pasteRightAway && !late && streaming && share && ClipboardWire.hostTakes(hostLevel)
    }

    private fun admit(now: Double): Boolean {
        arrivals.removeAll { !(now - it < 1.0) }
        if (arrivals.size >= ClipboardWire.PER_SECOND) return false
        arrivals.add(now)
        return true
    }
}
