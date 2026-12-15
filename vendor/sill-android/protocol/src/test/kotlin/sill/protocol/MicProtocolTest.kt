package sill.protocol

import java.nio.ByteBuffer
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** Kind 48 fixtures. No microphone, no codec, and no clock but the one the test passes in. */
class MicProtocolTest {
    private val now = 1_700_000_000_000L
    private val eld = byteArrayOf(0xF8.toByte(), 0xE0.toByte(), 0x08)

    @Test fun microphoneSetupIsOptInAndNeverCarriesAGrant() {
        assertEquals(1, Payloads.hello("1", "2", "fixture", scopedMicSetup = true)["scopedMicSetup"])
        assertFalse(Payloads.hello("1", "2", "fixture").containsKey("scopedMicSetup"))
        val list = mapOf("scopedWindow" to true, "active" to Source.Window(5).toJson())
        for (state in ScopedMicrophoneSetup.entries) {
            val payload = Json.write(list + ("scopedMicSetup" to state.wire)).toByteArray()
            val decoded = assertNotNull(WindowList.parse(payload))
            assertEquals(state, decoded.scopedMicSetup)
            assertNull(decoded.scopedMic)
            assertNull(decoded.microphone)
        }
        val locked = list + mapOf("locked" to true, "scopedMicSetup" to "reselect")
        assertNull(assertNotNull(WindowList.parse(Json.write(locked).toByteArray())).scopedMicSetup)
    }

    @Test fun audioSpecificConfigObjectType() {
        assertEquals(39, MicAsc.audioObjectType(eld))
        assertTrue(MicAsc.isEld(eld))
        assertEquals(2, MicAsc.audioObjectType(byteArrayOf(0x10, 0x00)))
        assertFalse(MicAsc.isEld(byteArrayOf(0x10, 0x00)))
        assertNull(MicAsc.audioObjectType(byteArrayOf(0xF8.toByte())))
    }

    @Test fun pcmFormatFixture() {
        val format = MicFormat.pcmEpoch(7)
        assertEquals(MicFixtures.PCM_EPOCH_7, Json.write(format.toJson()))
        val bytes = MicMessage.Format(format).bytes()!!
        assertEquals(MicFixtures.pcmEpoch7().toList(), bytes.toList())
        val parsed = MicMessage.parse(bytes) as MicMessage.Format
        assertEquals(MicCodec.PCM_S16LE, parsed.format.codec)
        assertEquals(7, parsed.format.epoch)
        assertNull(parsed.format.bitrate)
        assertNull(parsed.format.cookie)
        assertTrue(parsed.format.isValid())
    }

    @Test fun pcmBitrateFormIsAcceptedAndNotCanonical() {
        val parsed = MicFormat.parse(MicFixtures.PCM_EPOCH_7_BITRATE.toByteArray())!!
        assertTrue(parsed.isValid())
        assertEquals(MicCodec.PCM_BITRATE, parsed.bitrate)
        assertFalse(Json.write(MicFormat.pcmEpoch(7).toJson()).contains("bitrate"))
        assertFalse(Json.write(MicFormat.pcmEpoch(7).toJson()).contains("cookie"))
    }

    @Test fun pcmRejectsAacShapedFields() {
        assertFalse(MicFormat.pcmEpoch(7, bitrate = 64_000).isValid())
        assertFalse(MicFormat(
            codec = MicCodec.PCM_S16LE, sampleRate = 48000, channels = 1, framesPerPacket = 512,
            primingFrames = 0, epoch = 7,
        ).isValid())
        assertFalse(MicFormat.pcmEpoch(7).let {
            MicFormat(it.codec, it.sampleRate, it.channels, it.framesPerPacket, 240, null, 7, byteArrayOf(1), null, null)
        }.isValid())
        assertFalse(MicFormat(
            codec = MicCodec.PCM_S16LE, sampleRate = 44100, channels = 1, framesPerPacket = 480,
            primingFrames = 0, epoch = 7,
        ).isValid())
        assertNull(MicMessage.parse(byteArrayOf(1) + """{"codec":"pcm-s16le"}""".toByteArray()))
    }

    @Test fun aacEldEpochRoundTrip() {
        val format = MicFormat.aacEpoch(3, primingFrames = 240, cookie = eld, framesPerPacket = 480)
        assertTrue(format.isValid())
        val parsed = MicMessage.parse(MicMessage.Format(format).bytes()!!) as MicMessage.Format
        assertEquals(MicCodec.AAC_ELD, parsed.format.codec)
        assertEquals(240, parsed.format.primingFrames)
        assertEquals(64_000, parsed.format.bitrate)
        assertTrue(parsed.format.cookie!!.contentEquals(eld))
        assertFalse(MicFormat.aacEpoch(3, 240, byteArrayOf(0x10, 0x00)).isValid())
        assertFalse(MicFormat.aacEpoch(3, 240, ByteArray(0)).isValid())
    }

    @Test fun offerClaimPauseAndEnd() {
        assertEquals("""{"claim":true}""", Json.write(MicFormat.offer(claim = true).toJson()))
        assertEquals("{}", Json.write(MicFormat.offer().toJson()))
        val paused = MicMessage.parse(MicMessage.Format(MicFormat.offer(pause = "nope")).bytes()!!) as MicMessage.Format
        assertEquals(MicFormat.PAUSE_UNAVAILABLE, paused.format.knownPause())
        assertEquals(MicFormat.PAUSE_BACKGROUND, MicFormat.offer(pause = "background").knownPause())
        val end = MicMessage.End.bytes()!!
        assertEquals(listOf(3), end.map { it.toInt() and 0xFF })
        assertTrue(MicMessage.parse(end) is MicMessage.End)
        assertNull(MicMessage.parse(byteArrayOf(3, 0)))
        assertNull(MicMessage.parse(ByteArray(0)))
        assertNull(MicMessage.parse(byteArrayOf(9)))
    }

    @Test fun formatAndPacketCaps() {
        assertNull(MicMessage.parse(ByteArray(4097) { 1 }))
        assertNull(MicMessage.parse(ByteArray(16385) { 2 }))
        assertNull(MicPackets(1, 0, true, List(11) { ByteArray(960) }).bytes(pcm = true))
        assertNull(MicPackets(1, 0, true, emptyList()).bytes(pcm = true))
        assertNull(MicPackets(1, 0, true, listOf(ByteArray(959))).bytes(pcm = true))
        assertNotNull(MicPackets(1, 0, false, List(10) { ByteArray(4) }).bytes(pcm = false))
    }

    @Test fun pcmPacketHeaderIsBigEndianAndSamplesUntouched() {
        val samples = ByteArray(960)
        samples[0] = 0x34
        samples[1] = 0x12
        val raw = MicFixtures.onePcmPacket(epoch = 0x0102, seq = 0x03040506L, segmentStart = true, packet = samples)
        assertEquals(9 + 2 + 960, raw.size)
        assertTrue(raw.size <= MicCodec.MAX_PACKETS_PAYLOAD)
        val b = ByteBuffer.wrap(raw)
        assertEquals(2, b.get().toInt() and 0xFF)
        assertEquals(0x0102, b.short.toInt() and 0xFFFF)
        assertEquals(0x03040506L, b.int.toLong() and 0xFFFF_FFFFL)
        assertEquals(1, b.get().toInt() and 0xFF)
        assertEquals(1, b.get().toInt() and 0xFF)
        assertEquals(960, b.short.toInt() and 0xFFFF)
        assertEquals(0x34, raw[11])
        assertEquals(0x12, raw[12])
        val parsed = MicPackets.parse(raw)!!
        assertEquals(0x0102, parsed.epoch)
        assertEquals(0x03040506L, parsed.seq)
        assertTrue(parsed.segmentStart)
        assertEquals(1, parsed.packets.size)
        assertTrue(parsed.packets[0].contentEquals(samples))
    }

    @Test fun tenPacketsThenNextStampAndATornBufferIsDropped() {
        val frames = List(10) { i -> ByteArray(960) { i.toByte() } }
        val raw = MicPackets(4, 20, false, frames).bytes(pcm = true)!!
        assertEquals(9 + 10 * (2 + 960), raw.size)
        val parsed = MicPackets.parse(raw)!!
        assertEquals(10, parsed.packets.size)
        assertEquals(20L, parsed.seq)
        assertFalse(parsed.segmentStart)
        assertEquals(1_700_000_000_100L, MicTime.stampMs(1_700_000_000_000L, 10))
        assertEquals(1_700_000_000_100L, Math.round(MicTime.seconds(1_700_000_000_100L) * 1000.0))
        val torn = raw.copyOf(raw.size - 1)
        assertNull(MicPackets.parse(torn))
        val flags = raw.copyOf()
        flags[7] = 0x03
        assertTrue(MicPackets.parse(flags)!!.segmentStart)
        val extra = raw + byteArrayOf(0)
        assertNull(MicPackets.parse(extra))
    }

    @Test fun framedEndUsesKind48AndTheGivenClock() {
        val framed = Wire.encode(Kind.MICROPHONE, byteArrayOf(3), timestamp = 1_700_000_000.5)
        assertEquals(15, framed.size)
        assertEquals(48, framed[0].toInt() and 0xFF)
        val header = ByteBuffer.wrap(framed)
        header.get()
        assertEquals(1_700_000_000.5, header.double)
        assertEquals(0, header.get().toInt())
        assertEquals(1, header.int)
    }

    @Test fun choosePrefersAdvertisedPcm() {
        assertEquals(MicCodec.PCM_S16LE, MicCodec.choose(listOf(MicCodec.AAC_ELD, MicCodec.PCM_S16LE), makesAacEld = true))
        assertEquals(MicCodec.AAC_ELD, MicCodec.choose(listOf(MicCodec.AAC_ELD), makesAacEld = true))
        assertNull(MicCodec.choose(listOf(MicCodec.AAC_ELD), makesAacEld = false))
        assertNull(MicCodec.choose(null, makesAacEld = true))
        assertNull(MicCodec.choose(emptyList(), makesAacEld = true))
        assertEquals(MicState.IN_USE, MicState.parse(mapOf("microphone" to mapOf("state" to "inUse", "codecs" to listOf("pcm-s16le"))))!!.known)
        assertNull(MicState.parse(mapOf("settings" to emptyMap<String, Any?>())))
    }

    @Test fun windowListMicrophone() {
        val with = WindowList.parse("""{"macName":"Mac","windows":[],"active":{"none":{}},"microphone":1}""".toByteArray())!!
        assertEquals(1, with.microphone)
        val without = WindowList.parse("""{"macName":"Mac","windows":[],"active":{"desktop":{}}}""".toByteArray())!!
        assertNull(without.microphone)
        val off = WindowList.parse("""{"macName":"Mac","windows":[],"active":{"none":{}},"microphone":0}""".toByteArray())!!
        assertEquals(0, off.microphone)
    }

    @Test fun noAudioUntilConsentSessionPermissionAndInUse() {
        val s = session()
        assertTrue(s.evaluate(now).messages.isEmpty())
        s.setConsent(true)
        assertTrue(types(s.evaluate(now)).isEmpty())
        s.setSessionActive(true)
        assertTrue(types(s.evaluate(now)).isEmpty())
        s.setPermissionGranted(true)
        s.setInForeground(true)
        s.setMicrophoneGeneration(1)
        assertTrue(types(s.evaluate(now)).isEmpty())
        s.setHost(MicState(MicState.IDLE, listOf(MicCodec.PCM_S16LE), null))
        val offer = s.evaluate(now)
        assertEquals(listOf(1), types(offer))
        assertEquals(MicCaptureMode.OFF, offer.capture)
        assertTrue(s.pushPcm(listOf(pcm()), now, true).isEmpty())
        assertEquals("""{"claim":true}""", jsonOf(offer))
        assertTrue(s.evaluate(now).messages.isEmpty())
    }

    @Test fun inUsePcmSendsFormatThenTenMillisecondPackets() {
        val s = session(lastEpoch = 6)
        arm(s)
        s.setHost(MicState(MicState.IN_USE, listOf(MicCodec.AAC_ELD, MicCodec.PCM_S16LE), null))
        val started = s.evaluate(now)
        assertEquals(MicCaptureMode.PCM, started.capture)
        val format = (MicMessage.parse(started.messages.single().payload) as MicMessage.Format).format
        assertEquals(MicCodec.PCM_S16LE, format.codec)
        assertEquals(7, format.epoch)
        assertEquals(true, format.claim)
        assertEquals(0, format.primingFrames)
        assertEquals(480, format.framesPerPacket)
        assertNull(format.cookie)
        assertNull(format.bitrate)
        val first = s.pushPcm(List(10) { pcm(it) }, now, segmentStart = true)
        assertEquals(1, first.size)
        assertEquals(now / 1000.0, first[0].timestamp)
        val parsed = MicPackets.parse(first[0].payload)!!
        assertEquals(7, parsed.epoch)
        assertEquals(0L, parsed.seq)
        assertTrue(parsed.segmentStart)
        assertEquals(10, parsed.packets.size)
        assertEquals(960, parsed.packets[0].size)
        s.onPacketsWritten()
        val second = s.pushPcm(listOf(pcm(3)), MicTime.stampMs(now, 10), segmentStart = false)
        val next = MicPackets.parse(second.single().payload)!!
        assertEquals(10L, next.seq)
        assertFalse(next.segmentStart)
        assertEquals(MicTime.seconds(MicTime.stampMs(now, 10)), second.single().timestamp)
        assertTrue(s.evaluate(now).messages.isEmpty())
    }

    @Test fun gatesDropPackets() {
        val s = session(lastEpoch = 6)
        arm(s)
        s.setHost(inUse())
        s.evaluate(now)
        s.setPermissionGranted(false)
        val ended = s.evaluate(now)
        assertEquals(listOf(3), types(ended))
        assertEquals(MicCaptureMode.OFF, ended.capture)
        assertTrue(s.pushPcm(listOf(pcm()), now, true).isEmpty())

        val busy = session()
        arm(busy)
        busy.setHost(inUse())
        busy.setMicrophoneBusy(true)
        val pause = busy.evaluate(now)
        assertEquals(MicCaptureMode.OFF, pause.capture)
        assertEquals(MicFormat.PAUSE_BUSY, (MicMessage.parse(pause.messages.single().payload) as MicMessage.Format).format.pause)
        assertTrue(busy.pushPcm(listOf(pcm()), now, true).isEmpty())

        busy.setMicrophoneBusy(false)
        val resumed = busy.evaluate(now)
        assertEquals(MicCaptureMode.PCM, resumed.capture)
        assertEquals(MicCodec.PCM_S16LE, (MicMessage.parse(resumed.messages.single().payload) as MicMessage.Format).format.codec)

        busy.setMicrophoneBusy(true)
        assertEquals(MicFormat.PAUSE_BUSY, (MicMessage.parse(busy.evaluate(now).messages.single().payload) as MicMessage.Format).format.pause)
        busy.setConsent(false)
        assertEquals(listOf(3), types(busy.evaluate(now)))
        busy.setMicrophoneBusy(false)
        val afterRevoke = busy.evaluate(now)
        assertEquals(MicCaptureMode.OFF, afterRevoke.capture)
        assertTrue(afterRevoke.messages.isEmpty())
    }

    @Test fun backgroundPauseAndNewEpochOnReturn() {
        val s = session(lastEpoch = 6)
        arm(s)
        s.setHost(inUse())
        s.evaluate(now)
        s.setInForeground(false)
        val paused = s.evaluate(now)
        assertEquals(MicFormat.PAUSE_BACKGROUND, (MicMessage.parse(paused.messages.single().payload) as MicMessage.Format).format.pause)
        assertTrue(s.pushPcm(listOf(pcm()), now, true).isEmpty())
        s.setInForeground(true)
        val again = s.evaluate(now)
        assertEquals(8, (MicMessage.parse(again.messages.single().payload) as MicMessage.Format).format.epoch)
        assertFalse(jsonOf(again).contains("claim"))
    }

    @Test fun aacOnlyWhenPcmIsNotAdvertisedAndEldCookieChecks() {
        val s = session(aac = true, lastEpoch = 0)
        arm(s)
        s.setHost(MicState(MicState.IN_USE, listOf(MicCodec.AAC_ELD), null))
        val started = s.evaluate(now)
        assertEquals(MicCaptureMode.AAC, started.capture)
        assertTrue(started.messages.isEmpty())
        assertTrue(s.pushAac(listOf(byteArrayOf(1, 2, 3)), now, true).isEmpty())
        val bad = s.noteAacFormat(byteArrayOf(0x10, 0x00), 240, 480, 64_000, now)
        assertEquals(MicCaptureMode.OFF, bad.capture)
        assertEquals(MicFormat.PAUSE_UNAVAILABLE, (MicMessage.parse(bad.messages.single().payload) as MicMessage.Format).format.knownPause())

        val ok = session(aac = true, lastEpoch = 1)
        arm(ok)
        ok.setHost(MicState(MicState.IN_USE, listOf(MicCodec.AAC_ELD), null))
        ok.evaluate(now)
        val fmt = ok.noteAacFormat(eld, 240, 480, 64_000, now)
        assertEquals(MicCaptureMode.AAC, fmt.capture)
        assertEquals(MicCodec.AAC_ELD, (MicMessage.parse(fmt.messages.single().payload) as MicMessage.Format).format.codec)
        val audio = ok.pushAac(listOf(byteArrayOf(9, 8, 7)), now, true).single()
        val packets = MicPackets.parse(audio.payload)!!
        assertEquals(2, packets.epoch)
        assertTrue(byteArrayOf(9, 8, 7).contentEquals(packets.packets.single()))
    }

    @Test fun unsupportedAacDoesNotTransmit() {
        val s = session(aac = false)
        arm(s)
        s.setHost(MicState(MicState.IN_USE, listOf(MicCodec.AAC_ELD), null))
        val d = s.evaluate(now)
        assertEquals(MicCaptureMode.OFF, d.capture)
        assertEquals(MicFormat.PAUSE_UNAVAILABLE, (MicMessage.parse(d.messages.single().payload) as MicMessage.Format).format.pause)
        assertTrue(s.pushPcm(listOf(pcm()), now, true).isEmpty())
        assertTrue(s.pushAac(listOf(byteArrayOf(1)), now, true).isEmpty())
    }

    @Test fun brokenPcmFallsThroughToAdvertisedAac() {
        val s = session(aac = true, lastEpoch = 4)
        arm(s)
        s.setHost(inUse(listOf(MicCodec.PCM_S16LE, MicCodec.AAC_ELD)))
        assertEquals(MicCaptureMode.PCM, s.evaluate(now).capture)
        s.markCaptureBroken(MicCodec.PCM_S16LE)
        val next = s.evaluate(now)
        assertEquals(MicCaptureMode.AAC, next.capture)
        assertTrue(next.messages.isEmpty())
    }

    @Test fun refusedHostGetsNoFurtherKind48() {
        val s = session()
        arm(s)
        s.setHost(inUse())
        assertEquals(MicCaptureMode.PCM, s.evaluate(now).capture)
        s.setHost(MicState(MicState.REFUSED, null, null))
        val d = s.evaluate(now)
        assertTrue(d.messages.isEmpty())
        assertEquals(MicCaptureMode.OFF, d.capture)
        assertTrue(s.pushPcm(listOf(pcm()), now, true).isEmpty())
    }

    @Test fun twoUnackedPacketMessagesThenDrop() {
        val s = session()
        arm(s)
        s.setHost(inUse())
        s.evaluate(now)
        assertEquals(1, s.pushPcm(listOf(pcm()), now, true).size)
        assertEquals(1, s.pushPcm(listOf(pcm()), MicTime.stampMs(now, 1), false).size)
        assertTrue(s.pushPcm(listOf(pcm()), MicTime.stampMs(now, 2), false).isEmpty())
        assertEquals(1, s.droppedPacketMessages)
        s.onPacketsWritten()
        assertEquals(1, s.pushPcm(listOf(pcm()), MicTime.stampMs(now, 3), false).size)
    }

    @Test fun consentOffEndsAndALaterOnClaimsAgain() {
        val s = session(lastEpoch = 6)
        arm(s)
        s.setHost(inUse())
        s.evaluate(now)
        s.setConsent(false)
        assertEquals(listOf(3), types(s.evaluate(now)))
        s.setConsent(true)
        val again = s.evaluate(now)
        assertTrue(jsonOf(again).contains(""""claim":true"""))
        assertEquals(8, (MicMessage.parse(again.messages.single().payload) as MicMessage.Format).format.epoch)
    }

    @Test fun generationZeroAndMissingListSendNothing() {
        val s = session()
        arm(s)
        s.setMicrophoneGeneration(0)
        s.setHost(inUse())
        assertTrue(s.evaluate(now).messages.isEmpty())
        s.setMicrophoneGeneration(null)
        assertTrue(s.evaluate(now).messages.isEmpty())
        s.setMicrophoneGeneration(2)
        assertTrue(s.evaluate(now).messages.isEmpty())
    }

    @Test fun panelCopy() {
        assertEquals("This Mac does not take a phone microphone yet.", MicStatus.panel(MicSnapshot()).detail)
        val waiting = MicStatus.panel(MicSnapshot(
            consent = true, permissionGranted = true, foreground = true, microphoneGeneration = 1,
            host = MicState(MicState.IDLE, listOf(MicCodec.PCM_S16LE), null),
        ))
        assertEquals("Waiting for a Mac app to use this microphone.", waiting.detail)
        assertTrue(waiting.consent)
        val live = MicStatus.panel(MicSnapshot(
            consent = true, permissionGranted = true, foreground = true, microphoneGeneration = 1,
            host = MicState(MicState.IN_USE, listOf(MicCodec.PCM_S16LE), null),
        ))
        assertEquals("The Mac is using this microphone.", live.detail)
    }

    private fun session(aac: Boolean = false, lastEpoch: Int = 0) = MicSession(makesAacEld = aac, lastEpoch = lastEpoch)

    private fun arm(s: MicSession) {
        s.setConsent(true)
        s.setSessionActive(true)
        s.setPermissionGranted(true)
        s.setInForeground(true)
        s.setMicrophoneGeneration(1)
    }

    private fun inUse(codecs: List<String> = listOf(MicCodec.PCM_S16LE)) = MicState(MicState.IN_USE, codecs, null)

    private fun pcm(n: Int = 0) = ByteArray(960) { n.toByte() }

    private fun types(d: MicDecision) = d.messages.map { it.payload[0].toInt() and 0xFF }

    private fun jsonOf(d: MicDecision): String {
        val payload = d.messages.single().payload
        return payload.copyOfRange(1, payload.size).toString(Charsets.UTF_8)
    }
}
