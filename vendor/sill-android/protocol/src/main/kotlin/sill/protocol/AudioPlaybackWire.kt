package sill.protocol

import java.nio.ByteBuffer
import java.util.Base64

/** The kind 43 envelope shared with StreamProtocol/Audio.swift on the Mac. */
object AudioPlaybackWire {
    const val FORMAT = 1
    const val PACKETS = 2
    const val AAC_ELD = "aac-eld"
    const val SAMPLE_RATE = 48_000
    const val CHANNELS = 2
    const val SCOPED_GENERATION = 1
    private const val HEADER_BYTES = 9
    private const val MAX_FORMAT_BYTES = 4096
    private const val MAX_PACKETS_BYTES = 16384

    data class Packets(val epoch: Int, val sequence: UInt, val segmentStart: Boolean, val frames: List<ByteArray>)
    data class Format(val epoch: Int, val framesPerPacket: Int, val primingFrames: Int, val asc: ByteArray)
    data class ScopedGrant internal constructor(
        val token: String,
        val source: Source,
        val launchID: String?,
        val generation: String? = null,
        val display: String? = null,
    )

    /** The scoped app-window offer used by voice chat. */
    fun grant(list: WindowList?): String? {
        if (list?.active !is Source.Window) return null
        return scopedToken(list)
    }

    /** [admitsViewerMirror] comes from the session and applies to this exact list. */
    fun scopedGrant(list: WindowList?, admitsViewerMirror: Boolean): ScopedGrant? {
        if (list == null) return null
        val token = scopedToken(list) ?: return null
        return when (val source = list.active) {
            is Source.Window -> ScopedGrant(token, source, list.launchID)
            Source.Desktop -> {
                if (!admitsViewerMirror || list.offConsole == true) return null
                val launch = list.launchID?.takeIf { it.isNotEmpty() } ?: return null
                val modes = list.viewerModes?.takeIf {
                    it.active == "mirror" && "mirror" in it.offered && ScopedField.validToken(it.generation)
                } ?: return null
                val display = modes.mirror?.display
                // The audio token follows the display capture. Control can rotate the offer without replacing it.
                // Older peers without display metadata still bind audio to the mode generation.
                ScopedGrant(token, source, launch, generation = modes.generation.takeIf { display == null }, display = display)
            }
            Source.None -> null
        }
    }

    private fun scopedToken(list: WindowList?): String? {
        if (list?.scopedWindow != true || list.locked == true) return null
        return list.scopedAudio?.takeIf(ScopedField::validToken)
    }

    fun formatHeader(payload: ByteArray): Map<String, Any?>? {
        if (payload.size !in 2..MAX_FORMAT_BYTES || payload[0].toInt() != FORMAT) return null
        return Json.parseObject(payload.copyOfRange(1, payload.size))
    }

    fun format(json: Map<String, Any?>): Format? = format(json, "app")

    fun format(json: Map<String, Any?>, grant: ScopedGrant, subscription: String): Format? {
        if (json["grant"] != grant.token || json["subscription"] != subscription) return null
        return when (grant.source) {
            is Source.Window -> format(json, "app")
            Source.Desktop -> format(json, "desktop")
            Source.None -> null
        }
    }

    private fun format(json: Map<String, Any?>, source: String): Format? {
        if (json["source"] != source || json["codec"] != AAC_ELD ||
            json["sampleRate"] != SAMPLE_RATE.toLong() || json["channels"] != CHANNELS.toLong()) return null
        val epoch = json["epoch"] as? Long ?: return null
        val frames = json["framesPerPacket"] as? Long ?: return null
        val priming = json["primingFrames"] as? Long ?: return null
        if (epoch !in 0L..65535L || (frames != 480L && frames != 512L) || priming !in 0 until frames) return null
        val cookie = try {
            Base64.getDecoder().decode(json.str("cookie") ?: return null)
        } catch (_: IllegalArgumentException) {
            return null
        }
        val config = asc(cookie) ?: return null
        // Escape AOT 39, 48 kHz index 3, stereo channel config 2, and Apple's non-SBR ELD mode.
        val expected = if (frames == 480L) 0x50 else 0x40
        if (config.size !in 4..64 || config[0].toInt() and 0xff != 0xf8 ||
            config[1].toInt() and 0xff != 0xe6 || config[2].toInt() and 0xff != expected) return null
        return Format(epoch.toInt(), frames.toInt(), priming.toInt(), config)
    }

    // AudioToolbox's encoder can wrap the ASC inside an ES_Descriptor. MediaCodec expects the
    // DecoderSpecificInfo itself as csd-0. Only audio MPEG-4 descriptors with bounded sizes count.
    private fun asc(cookie: ByteArray): ByteArray? {
        if (MicAsc.isEld(cookie)) return cookie
        val bytes = ByteBuffer.wrap(cookie)
        if (!readDescriptor(bytes, 3) || bytes.remaining() < 3) return null
        bytes.short // ES_ID
        val flags = bytes.get().toInt() and 0xe0
        if (flags != 0) return null
        if (!readDescriptor(bytes, 4) || bytes.remaining() < 13 || bytes.get().toInt() != 0x40) return null
        bytes.position(bytes.position() + 12)
        if (!readDescriptor(bytes, 5)) return null
        return ByteArray(bytes.remaining()).also { bytes.get(it) }
    }

    private fun readDescriptor(bytes: ByteBuffer, tag: Int): Boolean {
        if (!bytes.hasRemaining() || bytes.get().toInt() and 0xff != tag) return false
        var length = 0
        repeat(4) {
            if (!bytes.hasRemaining()) return false
            val octet = bytes.get().toInt() and 0xff
            length = (length shl 7) or (octet and 0x7f)
            if (octet and 0x80 == 0) {
                if (length > bytes.remaining()) return false
                bytes.limit(bytes.position() + length)
                return true
            }
        }
        return false
    }

    fun packets(payload: ByteArray): Packets? {
        if (payload.size !in HEADER_BYTES..MAX_PACKETS_BYTES || payload[0].toInt() != PACKETS) return null
        val bytes = ByteBuffer.wrap(payload).apply { get() }
        val epoch = bytes.short.toInt() and 0xffff
        val sequence = bytes.int.toUInt()
        val segmentStart = bytes.get().toInt() and 1 != 0
        val count = bytes.get().toInt() and 0xff
        if (count == 0) return null
        val frames = ArrayList<ByteArray>(count)
        repeat(count) {
            if (bytes.remaining() < Short.SIZE_BYTES) return null
            val length = bytes.short.toInt() and 0xffff
            if (length == 0 || length > bytes.remaining()) return null
            frames.add(ByteArray(length).also { bytes.get(it) })
        }
        if (bytes.hasRemaining()) return null
        return Packets(epoch, sequence, segmentStart, frames)
    }
}
