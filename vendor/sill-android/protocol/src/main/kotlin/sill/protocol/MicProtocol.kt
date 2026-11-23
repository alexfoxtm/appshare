package sill.protocol

import java.nio.ByteBuffer
import java.util.Base64

enum class ScopedMicrophoneSetup(val wire: String) {
    OFF("off"),
    DRIVER_UNAVAILABLE("driverUnavailable"),
    RESELECT("reselect");

    companion object {
        const val GENERATION = 1
    }
}

/**
 * Galaxy Fold microphone uplink, device to host, kind 48.
 *
 * Schema is Sill PR 415 at 879de9fd (`Microphone.swift`, `Audio.swift`, `HostSettings.swift`),
 * which is not in the installed 0.6.2 host. The Mac owner confirmed one extra generation-1 codec
 * beside AAC-ELD: `pcm-s16le`. A stock Sill host lists only `aac-eld` and drops any other codec.
 * This phone sends `pcm-s16le` only when kind 16's `codecs` advertises that exact string.
 *
 *   type 1  JSON MicrophoneFormat. Kind 43's audio keys, plus `claim` and `pause`.
 *           PCM epoch, canonical, bitrate and cookie omitted:
 *           {"channels":1,"codec":"pcm-s16le","epoch":N,"framesPerPacket":480,"primingFrames":0,"sampleRate":48000}
 *           `bitrate` 768000 is accepted when present. `epoch` is an integer in 0..65535.
 *   type 2  Kind 43 AudioPackets, byte for byte. 9-byte big-endian header, then each packet's
 *           big-endian length and bytes. PCM packets are 960 signed little-endian bytes (480
 *           samples, 10 ms). This sender writes 1 to 10 packets and never a larger message.
 *   type 3  The single byte 3. Share microphone turned off.
 *
 * The header timestamp is the device wall clock, in seconds, of the first sample in the message.
 * Packet i inside it is 10 ms later ([MicTime]). Format and end use the clock at send.
 * Caps: format payload 4096 bytes, packets payload 16384, type byte included.
 *
 * Nothing here opens a microphone. [MicSession] only decides. Audio leaves the phone only while
 * consent, an active session, runtime permission, a window list of microphone 1, and kind 16
 * `inUse` all hold, and the host advertised a codec this phone can make. PCM wins when it is
 * advertised, including when `aac-eld` is listed first.
 */
object MicCodec {
    const val GENERATION = 1
    const val AAC_ELD = "aac-eld"
    const val PCM_S16LE = "pcm-s16le"
    const val SAMPLE_RATE = 48_000
    const val CHANNELS = 1
    const val FRAMES_PER_PACKET = 480
    const val AAC_BITRATE = 64_000
    const val PCM_BITRATE = 768_000
    const val PACKETS_PER_MESSAGE = 10
    const val PCM_PACKET_BYTES = 960
    const val MAX_FORMAT_PAYLOAD = 4096
    const val MAX_PACKETS_PAYLOAD = 16384
    const val MAX_UNACKED_PACKET_MESSAGES = 2
    val AAC_PACKET_FRAMES = intArrayOf(480, 512)

    /**
     * PCM first when the host lists it. Otherwise AAC-ELD when this phone can encode it and the
     * host lists it. Null means send no audio (an older Mac, an empty list, or nothing in common).
     */
    fun choose(taken: List<String>?, makesAacEld: Boolean, pcmBroken: Boolean = false, aacBroken: Boolean = false): String? {
        if (taken == null) return null
        if (!pcmBroken && taken.any { it == PCM_S16LE }) return PCM_S16LE
        if (!aacBroken && makesAacEld && taken.any { it == AAC_ELD }) return AAC_ELD
        return null
    }
}

/** Millisecond wall clock plus 10 ms steps, so a 48 kHz packet lands on an exact boundary. */
object MicTime {
    const val STEP_MS = 10L

    fun stampMs(firstSampleMs: Long, packetIndex: Int): Long {
        require(packetIndex >= 0)
        return firstSampleMs + packetIndex * STEP_MS
    }

    fun seconds(ms: Long): Double = ms / 1000.0
}

/**
 * The first bytes of an AAC AudioSpecificConfig. Generation 1's AAC-ELD cookie is object type 39.
 * A cookie that is not ELD is not sent.
 */
object MicAsc {
    const val ELD = 39

    fun audioObjectType(csd: ByteArray): Int? {
        if (csd.isEmpty()) return null
        var bit = 0
        fun read(n: Int): Int? {
            var v = 0
            repeat(n) {
                val byte = bit ushr 3
                if (byte >= csd.size) return null
                val shift = 7 - (bit and 7)
                v = (v shl 1) or ((csd[byte].toInt() ushr shift) and 1)
                bit++
            }
            return v
        }
        val first = read(5) ?: return null
        if (first != 31) return first
        val extra = read(6) ?: return null
        return 32 + extra
    }

    fun isEld(csd: ByteArray): Boolean = audioObjectType(csd) == ELD
}

/** Type 1. Null fields are omitted, which is Swift's encodeIfPresent. */
class MicFormat(
    val codec: String? = null,
    val sampleRate: Int? = null,
    val channels: Int? = null,
    val framesPerPacket: Int? = null,
    val primingFrames: Int? = null,
    val bitrate: Int? = null,
    val epoch: Int? = null,
    val cookie: ByteArray? = null,
    val claim: Boolean? = null,
    val pause: String? = null,
) {
    fun isEpoch(): Boolean = codec != null

    fun knownPause(): String? {
        val p = pause ?: return null
        return if (p in PAUSES) p else PAUSE_UNAVAILABLE
    }

    fun isValid(): Boolean {
        if (sampleRate != null && sampleRate != MicCodec.SAMPLE_RATE) return false
        if (channels != null && channels != MicCodec.CHANNELS) return false
        if (framesPerPacket != null && framesPerPacket !in MicCodec.AAC_PACKET_FRAMES) return false
        if (primingFrames != null && primingFrames !in 0..2048) return false
        if (epoch != null && epoch !in 0..65535) return false
        if (cookie != null && cookie.size !in 1..256) return false
        if (bitrate != null && bitrate !in 8_000..320_000 && !(codec == MicCodec.PCM_S16LE && bitrate == MicCodec.PCM_BITRATE)) {
            return false
        }
        return when (codec) {
            null -> true
            MicCodec.AAC_ELD -> sampleRate != null && channels != null && framesPerPacket != null &&
                primingFrames != null && epoch != null && cookie != null && MicAsc.isEld(cookie) &&
                (bitrate == null || bitrate in 8_000..320_000)
            MicCodec.PCM_S16LE -> sampleRate == MicCodec.SAMPLE_RATE && channels == MicCodec.CHANNELS &&
                framesPerPacket == MicCodec.FRAMES_PER_PACKET && primingFrames == 0 && epoch != null &&
                cookie == null && (bitrate == null || bitrate == MicCodec.PCM_BITRATE)
            else -> false
        }
    }

    /** Alphabetical keys, matching Swift's JSONEncoder. */
    fun toJson(): Map<String, Any?> {
        val m = linkedMapOf<String, Any?>()
        if (bitrate != null) m["bitrate"] = bitrate
        if (channels != null) m["channels"] = channels
        if (claim != null) m["claim"] = claim
        if (codec != null) m["codec"] = codec
        if (cookie != null) m["cookie"] = Base64.getEncoder().encodeToString(cookie)
        if (epoch != null) m["epoch"] = epoch
        if (framesPerPacket != null) m["framesPerPacket"] = framesPerPacket
        if (pause != null) m["pause"] = pause
        if (primingFrames != null) m["primingFrames"] = primingFrames
        if (sampleRate != null) m["sampleRate"] = sampleRate
        return m
    }

    companion object {
        const val PAUSE_BACKGROUND = "background"
        const val PAUSE_BUSY = "busy"
        const val PAUSE_UNAVAILABLE = "unavailable"
        val PAUSES = listOf(PAUSE_BACKGROUND, PAUSE_BUSY, PAUSE_UNAVAILABLE)

        fun offer(claim: Boolean? = null, pause: String? = null) = MicFormat(claim = claim, pause = pause)

        fun pcmEpoch(epoch: Int, claim: Boolean? = null, bitrate: Int? = null) = MicFormat(
            codec = MicCodec.PCM_S16LE,
            sampleRate = MicCodec.SAMPLE_RATE,
            channels = MicCodec.CHANNELS,
            framesPerPacket = MicCodec.FRAMES_PER_PACKET,
            primingFrames = 0,
            bitrate = bitrate,
            epoch = epoch and 0xFFFF,
            claim = claim,
        )

        fun aacEpoch(epoch: Int, primingFrames: Int, cookie: ByteArray, framesPerPacket: Int = MicCodec.FRAMES_PER_PACKET,
                     bitrate: Int = MicCodec.AAC_BITRATE, claim: Boolean? = null) = MicFormat(
            codec = MicCodec.AAC_ELD,
            sampleRate = MicCodec.SAMPLE_RATE,
            channels = MicCodec.CHANNELS,
            framesPerPacket = framesPerPacket,
            primingFrames = primingFrames,
            bitrate = bitrate,
            epoch = epoch and 0xFFFF,
            cookie = cookie,
            claim = claim,
        )

        fun parse(json: ByteArray): MicFormat? {
            val m = Json.parseObject(json) ?: return null
            val cookie = m.str("cookie")?.let { text ->
                try {
                    Base64.getDecoder().decode(text)
                } catch (_: IllegalArgumentException) {
                    ByteArray(0)
                }
            }
            return MicFormat(
                codec = m.str("codec"),
                sampleRate = m.long("sampleRate")?.toInt(),
                channels = m.long("channels")?.toInt(),
                framesPerPacket = m.long("framesPerPacket")?.toInt(),
                primingFrames = m.long("primingFrames")?.toInt(),
                bitrate = m.long("bitrate")?.toInt(),
                epoch = m.long("epoch")?.toInt(),
                cookie = cookie,
                claim = m.bool("claim"),
                pause = m.str("pause"),
            )
        }
    }
}

/** Type 2. The type byte is the first of the 9 header bytes. */
class MicPackets(val epoch: Int, val seq: Long, val segmentStart: Boolean, val packets: List<ByteArray>) {
    /**
     * @param pcm require every packet to be exactly 960 bytes. AAC passes false.
     * The writer refuses 0 packets, more than 10, an empty packet, and anything over the cap.
     */
    fun bytes(pcm: Boolean): ByteArray? {
        if (packets.isEmpty() || packets.size > MicCodec.PACKETS_PER_MESSAGE) return null
        if (epoch !in 0..65535 || seq !in 0..0xFFFF_FFFFL) return null
        var body = 0
        for (p in packets) {
            if (p.isEmpty() || p.size > 65535) return null
            if (pcm && p.size != MicCodec.PCM_PACKET_BYTES) return null
            body += 2 + p.size
        }
        val total = HEADER_BYTES + body
        if (total > MicCodec.MAX_PACKETS_PAYLOAD) return null
        val b = ByteBuffer.allocate(total)
        b.put(MicMessage.TYPE_PACKETS.toByte())
        b.putShort((epoch and 0xFFFF).toShort())
        b.putInt(seq.toInt())
        b.put((if (segmentStart) 1 else 0).toByte())
        b.put(packets.size.toByte())
        for (p in packets) {
            b.putShort(p.size.toShort())
            b.put(p)
        }
        return b.array()
    }

    companion object {
        const val HEADER_BYTES = 9

        /** Upstream's reader: 1 to 255 packets, no trailing bytes, within the cap. Not the send bound. */
        fun parse(payload: ByteArray): MicPackets? {
            if (payload.size < HEADER_BYTES || payload.size > MicCodec.MAX_PACKETS_PAYLOAD) return null
            if ((payload[0].toInt() and 0xFF) != MicMessage.TYPE_PACKETS) return null
            val b = ByteBuffer.wrap(payload)
            b.get()
            val epoch = b.short.toInt() and 0xFFFF
            val seq = b.int.toLong() and 0xFFFF_FFFFL
            val flags = b.get().toInt() and 0xFF
            val count = b.get().toInt() and 0xFF
            if (count < 1) return null
            val packets = ArrayList<ByteArray>(count)
            repeat(count) {
                if (b.remaining() < 2) return null
                val n = b.short.toInt() and 0xFFFF
                if (b.remaining() < n) return null
                val p = ByteArray(n)
                b.get(p)
                packets.add(p)
            }
            if (b.hasRemaining()) return null
            return MicPackets(epoch, seq, flags and 1 == 1, packets)
        }
    }
}

sealed class MicMessage {
    class Format(val format: MicFormat) : MicMessage()
    class Packets(val packets: MicPackets, val pcm: Boolean) : MicMessage()
    object End : MicMessage()

    fun bytes(): ByteArray? = when (this) {
        is Format -> {
            if (!format.isValid()) return null
            val json = Json.bytes(format.toJson())
            if (1 + json.size > MicCodec.MAX_FORMAT_PAYLOAD) return null
            ByteArray(1 + json.size).also {
                it[0] = TYPE_FORMAT.toByte()
                json.copyInto(it, 1)
            }
        }
        is Packets -> packets.bytes(pcm)
        End -> byteArrayOf(TYPE_END.toByte())
    }

    companion object {
        const val TYPE_FORMAT = 1
        const val TYPE_PACKETS = 2
        const val TYPE_END = 3

        fun parse(payload: ByteArray): MicMessage? {
            if (payload.isEmpty()) return null
            return when (payload[0].toInt() and 0xFF) {
                TYPE_FORMAT -> {
                    if (payload.size > MicCodec.MAX_FORMAT_PAYLOAD) return null
                    val format = MicFormat.parse(payload.copyOfRange(1, payload.size)) ?: return null
                    if (!format.isValid()) return null
                    Format(format)
                }
                TYPE_PACKETS -> MicPackets.parse(payload)?.let { Packets(it, pcm = false) }
                TYPE_END -> if (payload.size == 1) End else null
                else -> null
            }
        }
    }
}

/** Kind 16's per-connection `microphone` object. An unknown state is read as off. */
class MicState(val state: String, val codecs: List<String>?, val device: String?) {
    val known: String get() = if (state in STATES) state else OFF
    val wanted: Boolean get() = known == IN_USE
    val takesOffers: Boolean get() = known == IDLE || known == ANOTHER || known == IN_USE

    companion object {
        const val OFF = "off"
        const val NOT_READY = "notReady"
        const val UNPAIRED = "unpaired"
        const val REFUSED = "refused"
        const val IDLE = "idle"
        const val ANOTHER = "another"
        const val IN_USE = "inUse"
        val STATES = listOf(OFF, NOT_READY, UNPAIRED, REFUSED, IDLE, ANOTHER, IN_USE)

        fun parse(hostSettings: Map<String, Any?>): MicState? {
            val m = hostSettings.obj("microphone") ?: return null
            val state = m.str("state") ?: return null
            val codecs = m.list("codecs")?.mapNotNull { it as? String }
            return MicState(state, codecs, m.str("device"))
        }
    }
}

class MicDatagram(val payload: ByteArray, val timestamp: Double, val packets: Boolean)

enum class MicCaptureMode { OFF, PCM, AAC }

class MicDecision(val messages: List<MicDatagram>, val capture: MicCaptureMode)

data class MicSnapshot(
    val consent: Boolean = false,
    val sessionActive: Boolean = false,
    val permissionGranted: Boolean = false,
    val foreground: Boolean = false,
    val microphoneBusy: Boolean = false,
    val microphoneGeneration: Int? = null,
    val host: MicState? = null,
)

data class MicPanel(val title: String, val detail: String, val consent: Boolean, val enabled: Boolean)

object MicStatus {
    const val TITLE = "Share microphone"

    fun panel(s: MicSnapshot): MicPanel {
        val hostOk = s.microphoneGeneration == MicCodec.GENERATION
        val detail = when {
            !hostOk && s.microphoneGeneration == 0 -> "The Mac has microphone sharing turned off."
            !hostOk -> "This Mac does not take a phone microphone yet."
            s.host?.known == MicState.REFUSED -> "The Mac refused the microphone. Wait a minute, then turn it on again."
            s.host?.known == MicState.UNPAIRED -> "Pair this phone with the Mac to share its microphone."
            s.host?.known == MicState.NOT_READY -> "The Mac is not ready to use this microphone."
            s.host?.known == MicState.ANOTHER -> {
                val name = s.host.device?.let { safeLabel(it) }?.takeIf { it.isNotEmpty() }
                if (name == null) "Another device is the Mac's microphone." else "Another device is the Mac's microphone: $name."
            }
            s.host?.wanted == true && s.consent && s.permissionGranted && s.foreground && !s.microphoneBusy ->
                "The Mac is using this microphone."
            s.consent && !s.foreground -> "Paused while AppShare is in the background."
            s.consent && s.microphoneBusy -> "Paused while another app uses the microphone."
            s.consent && !s.permissionGranted -> "Allow the microphone to share it."
            s.consent -> "Waiting for a Mac app to use this microphone."
            else -> "Turn this on to use this phone's microphone on the Mac."
        }
        return MicPanel(TITLE, detail, s.consent, hostOk || s.consent)
    }

    private fun safeLabel(s: String): String = s.filter { it >= ' ' && it != '\u007F' }.take(64)
}

/**
 * When kind 48 may be written. Packet bytes exist only from [pushPcm] and [pushAac], and those
 * return nothing unless [evaluate] has armed a recording. Call [evaluate] again after any input
 * change. [onPacketsWritten] releases the two-message send window.
 */
class MicSession(private val makesAacEld: Boolean, lastEpoch: Int) {
    private var epochCounter = lastEpoch and 0xFFFF
    private var consent = false
    private var prevConsent = false
    private var sessionActive = false
    private var permissionGranted = false
    private var foreground = false
    private var microphoneBusy = false
    private var microphoneGeneration: Int? = null
    private var host: MicState? = null
    private var claimArmed = false
    private var phase = Phase.SILENT
    private var codec: String? = null
    private var formatArmed = false
    private var seq = 0L
    private var pcmBroken = false
    private var aacBroken = false
    private var unacked = 0
    var droppedPacketMessages = 0
        private set
    val epoch: Int get() = epochCounter
    val recordingCodec: String? get() = if (phase == Phase.RECORDING) codec else null

    fun setConsent(on: Boolean) { consent = on }
    fun setSessionActive(on: Boolean) { sessionActive = on }
    fun setPermissionGranted(on: Boolean) { permissionGranted = on }
    fun setInForeground(on: Boolean) { foreground = on }
    fun setMicrophoneBusy(on: Boolean) { microphoneBusy = on }
    fun setMicrophoneGeneration(generation: Int?) { microphoneGeneration = generation }
    fun setHost(state: MicState?) { host = state }

    fun markCaptureBroken(which: String) {
        if (which == MicCodec.PCM_S16LE) pcmBroken = true
        if (which == MicCodec.AAC_ELD) aacBroken = true
    }

    fun onPacketsWritten(messages: Int = 1) {
        unacked = (unacked - messages).coerceAtLeast(0)
    }

    fun snapshot(): MicSnapshot = MicSnapshot(
        consent, sessionActive, permissionGranted, foreground, microphoneBusy, microphoneGeneration, host,
    )

    fun panel(): MicPanel = MicStatus.panel(snapshot())

    fun evaluate(nowMs: Long): MicDecision {
        val rose = consent && !prevConsent
        prevConsent = consent
        if (rose) claimArmed = true
        if (!consent) claimArmed = false
        val view = snapshot()
        if (view.host?.known == MicState.REFUSED) return silence()
        if (!canOffer(view)) return endIfSent(nowMs)
        if (!view.foreground) return pause(MicFormat.PAUSE_BACKGROUND, nowMs)
        if (view.microphoneBusy) return pause(MicFormat.PAUSE_BUSY, nowMs)
        if (view.host?.wanted != true) return offer(nowMs)
        val next = MicCodec.choose(view.host.codecs, makesAacEld, pcmBroken, aacBroken)
            ?: return pause(MicFormat.PAUSE_UNAVAILABLE, nowMs)
        return start(next, nowMs)
    }

    /**
     * AAC-ELD only. Call with the encoder's cookie before any packet. A cookie that is not ELD,
     * or a format outside generation 1, breaks AAC for this session and pauses.
     */
    fun noteAacFormat(cookie: ByteArray, primingFrames: Int, framesPerPacket: Int, bitrate: Int, nowMs: Long): MicDecision {
        if (phase != Phase.RECORDING || codec != MicCodec.AAC_ELD || formatArmed) {
            return MicDecision(emptyList(), captureMode())
        }
        val format = MicFormat.aacEpoch(epochCounter, primingFrames, cookie, framesPerPacket, bitrate, takeClaim())
        if (!format.isValid()) {
            aacBroken = true
            formatArmed = false
            codec = null
            return pause(MicFormat.PAUSE_UNAVAILABLE, nowMs)
        }
        formatArmed = true
        seq = 0
        return MicDecision(listOf(datagram(MicMessage.Format(format), nowMs, packets = false)), MicCaptureMode.AAC)
    }

    fun pushPcm(frames: List<ByteArray>, firstSampleMs: Long, segmentStart: Boolean): List<MicDatagram> =
        push(frames, firstSampleMs, segmentStart, MicCodec.PCM_S16LE, pcm = true)

    fun pushAac(packets: List<ByteArray>, firstSampleMs: Long, segmentStart: Boolean): List<MicDatagram> =
        push(packets, firstSampleMs, segmentStart, MicCodec.AAC_ELD, pcm = false)

    private fun push(frames: List<ByteArray>, firstSampleMs: Long, segmentStart: Boolean, want: String, pcm: Boolean): List<MicDatagram> {
        if (phase != Phase.RECORDING || codec != want || !formatArmed) return emptyList()
        if (unacked >= MicCodec.MAX_UNACKED_PACKET_MESSAGES) {
            droppedPacketMessages++
            return emptyList()
        }
        val message = MicMessage.Packets(MicPackets(epochCounter, seq, segmentStart, frames), pcm)
        val payload = message.bytes() ?: return emptyList()
        seq = (seq + frames.size) and 0xFFFF_FFFFL
        unacked++
        return listOf(MicDatagram(payload, MicTime.seconds(firstSampleMs), packets = true))
    }

    private fun canOffer(view: MicSnapshot): Boolean =
        view.consent && view.sessionActive && view.permissionGranted &&
            view.microphoneGeneration == MicCodec.GENERATION && view.host?.takesOffers == true

    private fun silence(): MicDecision {
        phase = Phase.SILENT
        codec = null
        formatArmed = false
        return MicDecision(emptyList(), MicCaptureMode.OFF)
    }

    private fun endIfSent(nowMs: Long): MicDecision {
        val messages = if (phase == Phase.SILENT) emptyList() else listOf(datagram(MicMessage.End, nowMs, packets = false))
        phase = Phase.SILENT
        codec = null
        formatArmed = false
        return MicDecision(messages, MicCaptureMode.OFF)
    }

    private fun offer(nowMs: Long): MicDecision {
        if (phase == Phase.OFFERED) return MicDecision(emptyList(), MicCaptureMode.OFF)
        phase = Phase.OFFERED
        codec = null
        formatArmed = false
        val format = MicFormat.offer(claim = takeClaim())
        return MicDecision(listOf(datagram(MicMessage.Format(format), nowMs, packets = false)), MicCaptureMode.OFF)
    }

    private fun pause(reason: String, nowMs: Long): MicDecision {
        if (phase == Phase.PAUSED && codec == reason) return MicDecision(emptyList(), MicCaptureMode.OFF)
        phase = Phase.PAUSED
        codec = reason
        formatArmed = false
        val format = MicFormat.offer(claim = takeClaim(), pause = reason)
        return MicDecision(listOf(datagram(MicMessage.Format(format), nowMs, packets = false)), MicCaptureMode.OFF)
    }

    private fun start(next: String, nowMs: Long): MicDecision {
        if (phase == Phase.RECORDING && codec == next && (formatArmed || next == MicCodec.AAC_ELD)) {
            return MicDecision(emptyList(), captureMode())
        }
        epochCounter = (epochCounter + 1) and 0xFFFF
        codec = next
        phase = Phase.RECORDING
        seq = 0
        formatArmed = next == MicCodec.PCM_S16LE
        val messages = if (next == MicCodec.PCM_S16LE) {
            val format = MicFormat.pcmEpoch(epochCounter, claim = takeClaim())
            listOf(datagram(MicMessage.Format(format), nowMs, packets = false))
        } else {
            emptyList()
        }
        return MicDecision(messages, captureMode())
    }

    private fun captureMode(): MicCaptureMode = when {
        phase == Phase.RECORDING && codec == MicCodec.PCM_S16LE -> MicCaptureMode.PCM
        phase == Phase.RECORDING && codec == MicCodec.AAC_ELD -> MicCaptureMode.AAC
        else -> MicCaptureMode.OFF
    }

    private fun takeClaim(): Boolean? {
        if (!claimArmed) return null
        claimArmed = false
        return true
    }

    private fun datagram(message: MicMessage, nowMs: Long, packets: Boolean): MicDatagram {
        val payload = checkNotNull(message.bytes()) { "microphone message is outside the send rules" }
        return MicDatagram(payload, MicTime.seconds(nowMs), packets)
    }

    private enum class Phase { SILENT, OFFERED, PAUSED, RECORDING }
}

/** Byte fixtures the Mac's audio path can match without a device. */
object MicFixtures {
    const val PCM_EPOCH_7 =
        """{"channels":1,"codec":"pcm-s16le","epoch":7,"framesPerPacket":480,"primingFrames":0,"sampleRate":48000}"""
    const val PCM_EPOCH_7_BITRATE =
        """{"bitrate":768000,"channels":1,"codec":"pcm-s16le","epoch":7,"framesPerPacket":480,"primingFrames":0,"sampleRate":48000}"""

    fun pcmEpoch7(): ByteArray = byteArrayOf(MicMessage.TYPE_FORMAT.toByte()) + PCM_EPOCH_7.toByteArray(Charsets.UTF_8)

    /** One 960-byte PCM packet. Header is big-endian. Samples are little-endian and are not rewritten. */
    fun onePcmPacket(epoch: Int, seq: Long, segmentStart: Boolean, packet: ByteArray): ByteArray =
        MicPackets(epoch, seq, segmentStart, listOf(packet)).bytes(pcm = true)!!
}
