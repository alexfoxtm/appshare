package sill.protocol

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertTrue

/** The typed code's PAKE against the Swift check's vectors (Tests/checks/pairing-pake) and RFC 7748. */
class PairingPAKETest {
    private fun bytes(s: String) = hex(s)
    private fun hex(b: ByteArray) = b.toHex()

    private val fpDev = Crypto.sha256("device".toByteArray())
    private val fpMac = Crypto.sha256("mac".toByteArray())

    @Test fun x25519IsRfc7748() {
        val a = bytes("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a")
        val nine = byteArrayOf(9) + ByteArray(31)
        assertEquals("8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a", hex(X25519.scalarMult(a, nine)))
        val bob = bytes("de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f")
        assertEquals("4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742", hex(X25519.scalarMult(a, bob)))
    }

    @Test fun generatorAndKeysMatchTheSwiftVectors() {
        val g = PairingPAKE.generator("482913", fpDev, fpMac)!!
        assertEquals("b507ddfd96518a6664f74fc586016ed6893df2782a4d76090ce600b18df7c74b", hex(g))
        assertTrue(PairingPAKE.onCurve(g), "the generator is a curve point, not a twist point")
        assertEquals(null, PairingPAKE.generator("48291", fpDev, fpMac))
        assertEquals(null, PairingPAKE.generator("48291x", fpDev, fpMac))
        val tr = PairingPAKE.transcript(fpDev, fpMac, ByteArray(32) { 0x11 }, ByteArray(32) { 0x22 })
        val (dev, mac) = PairingPAKE.keys(ByteArray(32) { it.toByte() }, tr)!!
        assertEquals("59c19b73d581b49276315897ddf4becfb8e036bf3d887eac99082480c897a4e7", hex(dev))
        assertEquals("836a58afa80f1b6e939fb1360cc60022f74c10d47329e39a31ce141ce259e979", hex(mac))
        assertEquals("590484", PairingCompareCode.code(mac))
    }

    @Test fun theTwoSidesAgreeOnlyWhenBothFingerprintsMatch() {
        val start = PairingPAKE.deviceStart("482913", fpDev, fpMac)!!
        val mac = PairingPAKE.macAnswer("482913", fpDev, fpMac, start.message)!!
        val fin = PairingPAKE.deviceFinish(start, mac.message)!!
        assertTrue(Crypto.equal(fin.macProof, mac.macProof))
        assertEquals(fin.compareCode, mac.compareCode)
        assertTrue(PairingPAKE.isValidDeviceProof(fin.deviceProof, mac.expectedDeviceProof))

        val relayed = PairingPAKE.deviceStart("482913", fpDev, Crypto.sha256("relay".toByteArray()))!!
        val far = PairingPAKE.macAnswer("482913", Crypto.sha256("relay2".toByteArray()), fpMac, relayed.message)!!
        val relayFinish = PairingPAKE.deviceFinish(relayed, far.message)!!
        assertFalse(Crypto.equal(relayFinish.macProof, far.macProof))
        assertNotEquals(relayFinish.compareCode, far.compareCode)
        assertFalse(PairingPAKE.isValidDeviceProof(relayFinish.deviceProof, far.expectedDeviceProof))
    }

    @Test fun aWrongCodeAndALowOrderMessageAgreeOnNothing() {
        val start = PairingPAKE.deviceStart("482913", fpDev, fpMac)!!
        val wrong = PairingPAKE.macAnswer("482914", fpDev, fpMac, start.message)!!
        val fin = PairingPAKE.deviceFinish(start, wrong.message)!!
        assertFalse(Crypto.equal(fin.macProof, wrong.macProof))
        assertFalse(PairingPAKE.isValidDeviceProof(fin.deviceProof, wrong.expectedDeviceProof))
        assertEquals(null, PairingPAKE.macAnswer("482913", fpDev, fpMac, ByteArray(32)))
        assertEquals(null, PairingPAKE.deviceFinish(start, ByteArray(32)))
        assertEquals(null, PairingPAKE.macAnswer("482913", fpDev, fpMac, ByteArray(31) { 1 }))
    }
}
