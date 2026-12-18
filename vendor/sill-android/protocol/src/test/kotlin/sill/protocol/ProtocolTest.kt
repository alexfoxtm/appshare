package sill.protocol

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.test.assertFalse
import java.util.Base64

/** Vectors from Scripts/sillclient.py's own implementation (Python hashlib/hmac) and openssl. */
class ProtocolTest {
    private val fpMac = Crypto.sha256("mac".toByteArray())
    private val fpDev = Crypto.sha256("dev".toByteArray())

    @Test fun macId() = assertEquals("6J5657TWXV835GZ8", MacId.make(fpMac))

    @Test fun pbkdf2AndProofs() {
        val k = Crypto.pbkdf2("123456789012", "appshare-pair-v1".toByteArray() + fpMac, 1000, 32)
        assertEquals("29f20e38dec2510b981506882c691dfbe0dbdfc80c772333488e29fccd933c6a", k.toHex())
        assertEquals(k.toHex(), Crypto.pbkdf2ByHand("123456789012".toByteArray(), "appshare-pair-v1".toByteArray() + fpMac, 1000, 32).toHex())
        assertEquals("eed55d61ec4d4e5acfa6bb4d352c80a2cdb9bea7c5e03fffa6167914dbc54bf7", PairingProof.deviceProof(k, fpDev, fpMac).toHex())
        assertEquals("2a74a733ca029fb98dcdd3b2cb0b2948c92f5664843adb9190b249f82f833805", PairingProof.macProof(k, fpMac, fpDev).toHex())
    }

    @Test fun recognitionTag() {
        val rk = ByteArray(32) { it.toByte() }
        val tag = RecognitionTag.make(rk, byteArrayOf(1, 2, 3, 4, 5, 6))
        assertEquals("AQIDBAUGVqDFreCI", tag)
        assertTrue(RecognitionTag.matches(tag, rk))
        assertFalse(RecognitionTag.matches("AQIDBAUGZbeEBvBH", rk))
        assertFalse(RecognitionTag.matches(tag, ByteArray(32)))
        assertTrue(RecognitionTag.matches(RecognitionTag.make(rk), rk))
    }

    @Test fun spkiFromOpensslCertificate() {
        val der = Base64.getDecoder().decode("MIIBbjCCAROgAwIBAgIUba+CM/KkA5x04y8fMlXQkBLO5YcwCgYIKoZIzj0EAwIwDDEKMAgGA1UEAwwBdDAeFw0yNjEwMTYxNzAwMDhaFw0yNjEwMTkxNzAwMDhaMAwxCjAIBgNVBAMMAXQwWTATBgcqhkjOPQIBBggqhkjOPQMBBwNCAASehyx1nnXhaHb1mbhdG1T2Y2B6qOpumapbzsYO+XMBiW5XbWLmLpATtnQFxbOFCzE+6gHLVGwcvcJUmRa89842o1MwUTAdBgNVHQ4EFgQU0yR3Mt6UKXprfR6LLb7KeNjc4HEwHwYDVR0jBBgwFoAU0yR3Mt6UKXprfR6LLb7KeNjc4HEwDwYDVR0TAQH/BAUwAwEB/zAKBggqhkjOPQQDAgNJADBGAiEAyprinbm3/dJ1AQ2m/yF3uYOCv9uIKmUqfNgMUPbyQn8CIQDe4tUSH0AuMU6KJubTRXMLqCF6FzZ20eUJVzcJxjMxcA==")
        assertEquals("f544ba3b56b912e24166c1ba08bcdfe4532e2f25912d2c7f24f4dd09b63eb57b", Spki.fingerprint(Spki.fromCertificate(der)).toHex())
    }

    @Test fun deviceIdentityRoundTrip() {
        val id = DeviceIdentity.generate()
        assertEquals(65, id.point.size)
        // The certificate parses, verifies with its own key, and carries the same SPKI.
        id.certificate.verify(id.publicKey)
        assertEquals(id.fingerprint.toHex(), Spki.fingerprint(Spki.fromCertificate(id.certificate.encoded)).toHex())
        assertEquals(id.fingerprint.toHex(), Spki.fingerprint(id.publicKey.encoded).toHex())
        val again = DeviceIdentity.load(id.privateKeyBytes(), id.publicKeyBytes())
        assertEquals(id.fingerprint.toHex(), again.fingerprint.toHex())
    }

    @Test fun damm() {
        // Make a valid code: 11 digits plus their check digit; any other last digit fails.
        val base = "12345678901"
        val check = (0..9).first { PairingCode.damm(base + it) == 0 }
        assertEquals(PairingCode.Problem.CHECK, PairingCode.check(base + ((check + 1) % 10)).second)
        assertEquals(base + check, PairingCode.check("1234-5678-901$check").first)
        assertEquals(PairingCode.Problem.LENGTH, PairingCode.check("12345").second)
    }

    @Test fun json() {
        val v = Json.parse("""{"a":[1,2.5,"x\u00e9\n"],"b":{"c":null,"d":true},"e":-3}""") as Map<*, *>
        assertEquals(listOf(1L, 2.5, "xé\n"), v["a"])
        assertEquals(-3L, v["e"])
        assertEquals("""{"pointer":{"_0":"leftDown","x":0.5,"y":0.25}}""", Json.write(Input.pointer(PointerAction.LEFT_DOWN, 0.5, 0.25)))
        assertEquals("""{"key":{"hidUsage":44,"down":true,"modifiers":1048576}}""", Json.write(Input.key(44, true, Modifiers.COMMAND)))
        assertEquals("""{"window":{"_0":42}}""", Json.write(Source.Window(42).toJson()))
        assertEquals("""{"desktop":{}}""", Json.write(Source.Desktop.toJson()))
        assertEquals("""{"text":{"_0":"\b"}}""", Json.write(Input.text("\u0008")))
    }

    @Test fun windowList() {
        val wl = WindowList.parse("""{"macName":"Mac","windows":[{"id":7,"title":"T","appName":"A","bundleID":"b","width":10,"height":20}],"active":{"window":{"_0":7}},"hostVersion":"0.5.1","gestures":1}""".toByteArray())
        assertNotNull(wl)
        assertEquals(Source.Window(7), wl.active)
        assertEquals(1, wl.windows.size)
        assertEquals(1, wl.gestures)
        assertNull(wl.clipboard)
        assertNull(wl.scopedWindow)
        assertNull(wl.terminalInput)
        assertNull(wl.scopedField)
        assertNull(wl.locked)
        assertNull(wl.windowPicker)
    }

    @Test fun framing() {
        val bytes = Wire.encode(Kind.PING, byteArrayOf(1, 2, 3), timestamp = 1.5)
        assertEquals(17, bytes.size)
        val m = MessageReader(bytes.inputStream()).next()!!
        assertEquals(Kind.PING, m.kind); assertEquals(1.5, m.timestamp); assertEquals(3, m.payload.size)
        assertNull(MessageReader(ByteArray(0).inputStream()).next())
    }

    @Test fun annexB() {
        val frame = byteArrayOf(0, 0, 0, 2, 0x26, 0x01, 0, 0, 0, 1, 0x02)
        assertEquals("000000012601" + "0000000102", Hevc.toAnnexB(frame, 4)!!.toHex())
        assertNull(Hevc.toAnnexB(byteArrayOf(0, 0, 0, 9, 1), 4))
    }

    @Test fun pairLink() {
        val k = fpMac
        val s = ByteArray(16) { 7 }
        val url = "appshare://pair?v=1&m=" + MacId.make(k) + "&k=" + B64u.encode(k) + "&s=" + B64u.encode(s) + "&n=My%20Mac&p=7455&a=100.1.2.3"
        val l = PairLink.parse(url)!!
        assertEquals("My Mac", l.name); assertEquals(7455, l.port); assertEquals(listOf("100.1.2.3" to 7455), l.addresses)
        assertNull(PairLink.parse(url.replace("v=1", "v=2")))
        assertNull(PairLink.parse(url.replace("appshare://pair", "sill://pair")))
        assertNull(PairLink.parse(url.replace("appshare://pair", "appshare://network-pair")))
        assertNull(PairLink.parse(url.replace("appshare://pair?", "appshare://network-pair?")))
        val l2 = PairLink.parse(url + "&a=%5Bfd7a%3A%3A1%5D&a=mac.ts.net%3A9000")!!
        assertEquals(listOf("100.1.2.3" to 7455, "fd7a::1" to 7455, "mac.ts.net" to 9000), l2.addresses)
    }

    @Test fun addresses() {
        assertEquals("h" to 7455, Address.parse("h", 7455))
        assertEquals("h" to 80, Address.parse("h:80", 7455))
        assertEquals("fe80::1" to 7455, Address.parse("fe80::1", 7455))
        assertEquals("::1" to 9, Address.parse("[::1]:9", 7455))
        assertNull(Address.parse("h:x", 7455))
        assertNull(Address.parse("", 7455))
        assertEquals("ab", SafeText.label("a\u0000b\n"))
    }

    @Test fun safeTextLabel() {
        assertEquals("abcd", SafeText.label("a\u202Bb\u2067c\u2069\u200Bd"))
        assertEquals("abcdefghi", SafeText.label("a\u2066b\u2067c\u2068d\u2069e\u202Af\u202Bg\u202Ch\u202Di"))
        assertEquals("abcde", SafeText.label("a\u202Db\u202Ec\u200Ed\u200F\u200Ce"))
        assertEquals("a b c", SafeText.label("a\nb\tc"))
        assertEquals("a b c", SafeText.label("a\r\n\u2028b\u00A0\u3000c"))
        assertEquals("iP[31ma d", SafeText.label("i\u0007P\u001B[31ma\u0085d\u009B"))
        assertEquals("iPad mini", SafeText.label("  iPad \u00A0\u3000  mini  "))
        assertEquals("", SafeText.label("\u202E\u0000\n "))
        assertEquals("abcde", SafeText.label("a\u001Cb\u001Dc\u001Ed\u001Fe"))
        assertEquals("a b", SafeText.label("a\u001C b"))
        // A cut keeps a surrogate-pair emoji whole (at most 64 grapheme clusters).
        val kept = SafeText.label("a".repeat(63) + "\uD83D\uDE00")
        assertEquals("a".repeat(63) + "\uD83D\uDE00", kept)
        assertFalse(kept.hasSurrogateGap())
        assertEquals("a".repeat(64), SafeText.label("a".repeat(64) + "\uD83D\uDE00", 64))
        // Extended grapheme clusters stay whole: a flag, a skin-tone emoji, combining marks,
        // a variation selector and a keycap. The 65th cluster is dropped whole.
        val a63 = "a".repeat(63)
        val a64 = "a".repeat(64)
        val flag = "\uD83C\uDDFA\uD83C\uDDF8"
        val skin = "\uD83D\uDC4D\uD83C\uDFFD"
        val combining = "e\u0301"
        val heart = "\u2764\uFE0F"
        val keycap = "1\uFE0F\u20E3"
        for (cluster in listOf(flag, skin, combining, heart, keycap)) {
            val whole = SafeText.label(a63 + cluster)
            assertEquals(a63 + cluster, whole)
            assertFalse(whole.hasSurrogateGap())
            assertEquals(a64, SafeText.label(a64 + cluster))
        }
        // SafeText removes format characters, including ZWJ, as Swift does, so a family sequence
        // becomes its separate emoji before the cut. Raw segmentation still keeps it whole.
        val family = "\uD83D\uDC68\u200D\uD83D\uDC69\u200D\uD83D\uDC67"
        assertEquals(a63 + "\uD83D\uDC68", SafeText.label(a63 + family))
        assertEquals(family.length, SafeText.graphemeEnd(family, 1))
        assertEquals(flag.length, SafeText.graphemeEnd(flag, 1))
        assertEquals(skin.length, SafeText.graphemeEnd(skin, 1))
        assertEquals(combining.length, SafeText.graphemeEnd(combining, 1))
    }

    private fun String.hasSurrogateGap(): Boolean {
        var i = 0
        while (i < length) {
            val c = this[i]
            if (Character.isHighSurrogate(c)) {
                if (i + 1 >= length || !Character.isLowSurrogate(this[i + 1])) return true
                i += 2
            } else {
                if (Character.isLowSurrogate(c)) return true
                i++
            }
        }
        return false
    }
}
