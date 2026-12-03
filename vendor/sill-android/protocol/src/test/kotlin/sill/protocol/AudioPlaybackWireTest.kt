package sill.protocol

import java.nio.ByteBuffer
import java.util.Base64
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class AudioPlaybackWireTest {
    private val grant = "2cbb8fc2-4090-4cef-9478-047ff8be8796"
    private val subscription = "6539ff5f-ae22-4b28-aab1-5463011679a7"
    // Cookies emitted by the Mac AudioToolbox encoder at 480 and 512 frames per packet.
    private val cookie480 = "0380808024000000048080801640140018000001f4000001f4000580808004f8e65000068080800102"
    private val cookie512 = "0380808024000000048080801640140018000001f4000001f4000580808004f8e64000068080800102"

    @Test fun sessionCheckAcceptsOnlyFixedScopedCodeAndRequest() {
        val reply = mapOf("scope" to grant, "request" to subscription, "code" to "micReceived")
        assertEquals(subscription, SessionCheck.parse(Json.bytes(reply))?.request)
        assertEquals("Recent microphone audio reached the Mac.", SessionCheck.parse(Json.bytes(reply))?.microphoneResult)
        assertNull(SessionCheck.parse(Json.bytes(reply + ("code" to "arbitrary text"))))
        assertNull(SessionCheck.parse(Json.bytes(reply - "request")))
    }

    @Test fun readsScopedAudioOfferAndMacEncoderHeaders() {
        val hello = Payloads.hello("0.0.1", "101", "Galaxy", scopedAudio = true)
        assertEquals(1, hello["scopedAudio"])
        assertEquals(listOf("aac-eld"), hello["audio"])
        assertFalse(Payloads.hello("0.0.1", "101", "Galaxy").containsKey("scopedAudio"))
        assertEquals(grant, AudioPlaybackWire.grant(windowList()))

        for ((frames, cookie, config) in listOf(Triple(480, cookie480, "f8e65000"), Triple(512, cookie512, "f8e64000"))) {
            val header = AudioPlaybackWire.formatHeader(format(frames, cookie))!!
            assertEquals(grant, header["grant"])
            assertEquals(subscription, header["subscription"])
            val parsed = AudioPlaybackWire.format(header)!!
            assertContentEquals(bytes(config), parsed.asc)
            assertEquals(65535, parsed.epoch)
            assertEquals(frames, parsed.framesPerPacket)
            assertEquals(frames / 2, parsed.primingFrames)
        }

        val parsed = AudioPlaybackWire.packets(packet())!!
        assertEquals(65535, parsed.epoch)
        assertEquals(UInt.MAX_VALUE, parsed.sequence)
        assertTrue(parsed.segmentStart)
        assertContentEquals(bytes("c00100"), parsed.frames.single())
    }

    @Test fun rejectsUnscopedLockedAndInvalidAudio() {
        assertNull(AudioPlaybackWire.grant(windowList(scoped = false)))
        assertNull(AudioPlaybackWire.grant(windowList(locked = true)))
        assertNull(AudioPlaybackWire.grant(windowList(token = "bad")))
        for (payload in listOf(format(512, cookie480), format(480, cookie480.dropLast(2)), format(480, "12100000"),
            format(480, cookie480, source = "desktop"))) {
            assertNull(AudioPlaybackWire.format(AudioPlaybackWire.formatHeader(payload)!!))
        }
        assertNull(AudioPlaybackWire.formatHeader(ByteArray(4097).apply { set(0, 1) }))
        assertNull(AudioPlaybackWire.packets(packet().copyOf(12)))
        assertNull(AudioPlaybackWire.packets(packet() + 0.toByte()))
    }

    private fun windowList(scoped: Boolean = true, locked: Boolean = false, token: String = grant) =
        WindowList.parse(Json.bytes(mapOf("scopedWindow" to scoped, "locked" to locked,
            "active" to Source.Window(20).toJson(), "scopedAudio" to token)))!!

    private fun format(frames: Int, cookie: String, source: String = "app"): ByteArray = byteArrayOf(1) + Json.bytes(mapOf(
        "source" to source, "codec" to "aac-eld", "sampleRate" to 48_000, "channels" to 2,
        "grant" to grant, "subscription" to subscription, "epoch" to 65535, "framesPerPacket" to frames,
        "primingFrames" to frames / 2, "cookie" to Base64.getEncoder().encodeToString(bytes(cookie))))

    private fun packet(): ByteArray = ByteBuffer.allocate(14).put(2).putShort((-1).toShort()).putInt(-1)
        .put(1).put(1).putShort(3).put(bytes("c00100")).array()

    private fun bytes(hex: String): ByteArray = hex.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
}
