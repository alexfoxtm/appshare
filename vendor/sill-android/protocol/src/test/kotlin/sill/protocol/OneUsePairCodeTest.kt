package sill.protocol

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/** A pairing QR secret pairs once. A second claim does not. Codes Match is not this gate. */
class OneUsePairCodeTest {
    @Test fun aSecondClaimDoesNotPairWhileTheFirstIsHeld() {
        val secret = ByteArray(16) { 4 }
        assertTrue(OneUsePairCode.claim(secret))
        try {
            assertFalse(OneUsePairCode.claim(secret.copyOf()))
            val link = PairLink("m", ByteArray(32) { 1 }, secret, "Mac", 9, emptyList())
            val error = assertFailsWith<Pairing.Failed> {
                Pairing.pairWithLink("192.168.1.9", 9, DeviceIdentity.generate(), "Phone", null, link)
            }
            assertEquals("That code was already used.", error.message)
        } finally {
            OneUsePairCode.finish(secret, false)
        }
    }

    @Test fun aSavedPairStaysSpent() {
        val secret = ByteArray(16) { 5 }
        assertTrue(OneUsePairCode.claim(secret))
        OneUsePairCode.finish(secret, true)
        assertFalse(OneUsePairCode.claim(secret.copyOf()))
    }

    @Test fun aFailedAttemptCanTryTheNextAddress() {
        val secret = ByteArray(16) { 6 }
        assertTrue(OneUsePairCode.claim(secret))
        OneUsePairCode.finish(secret, false)
        assertTrue(OneUsePairCode.claim(secret.copyOf()))
        OneUsePairCode.finish(secret, false)
    }
}
