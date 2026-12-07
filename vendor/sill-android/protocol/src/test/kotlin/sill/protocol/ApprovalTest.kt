package sill.protocol

import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** Shared approval vectors. The file is the oracle; this test calls the codec. */
class ApprovalTest {
    private val bag = Vectors.load()

    @Test fun policyRefusesPasswordTypingAndTheWritableLibDirectory() {
        assertFalse(ApprovalPolicy.typesMacPassword)
        assertFalse(ApprovalPolicy.passwordFallbackImplemented)
        assertFalse(ApprovalKeyPolicy.passcodeFallback)
        assertFalse(ApprovalKeyPolicy.deviceCredentialAllowed)
        assertTrue(ApprovalKeyPolicy.strongBoxRequired)
        assertTrue(ApprovalKeyPolicy.biometricStrong)
        assertEquals("dev.appshare.approval.enroll", ApprovalPolicy.enrollRight)
        assertEquals("/usr/local/libexec/appshare/pam_appshare.so", bag.text("module_path"))
        assertEquals("auth sufficient " + bag.text("module_path"), bag.text("sudo_line"))
        assertFalse(ApprovalSudoLocal.block.contains("/usr/local/lib/pam/"))
        assertNull(ApprovalAttestation.productionDigest)
    }

    @Test fun challengeRoundTripsAndTheSignatureVerifies() {
        val raw = bag.hex("sudo_challenge")
        val parsed = assertNotNull(ApprovalCodec.parseApprove(raw))
        assertEquals(bag.num("uid"), parsed.uid)
        assertEquals(bag.num("pid"), parsed.pid)
        assertEquals(bag.text("service"), parsed.service)
        assertEquals(bag.text("user"), parsed.user)
        assertEquals(bag.text("target"), parsed.targetUser)
        assertEquals(bag.text("tty"), parsed.tty)
        assertTrue(parsed.command.toByteArray(Charsets.UTF_8).contentEquals(bag.hex("command")))
        assertEquals(listOf(bag.text("requested0"), bag.text("requested1")), parsed.requestedBy)
        assertTrue(assertNotNull(ApprovalCodec.encodeApprove(parsed)).contentEquals(raw))
        assertTrue(ApprovalCrypto.verify(bag.hex("spki"), raw, bag.hex("sudo_sig")))
        assertFalse(ApprovalCrypto.verify(bag.hex("other_spki"), raw, bag.hex("sudo_sig")))
        assertFalse(ApprovalCrypto.verify(bag.hex("spki"), bag.hex("wrong_nonce"), bag.hex("sudo_sig")))
        assertTrue(ApprovalCrypto.verify(bag.hex("spki"), bag.hex("expired_challenge"), bag.hex("expired_sig")))
        assertNull(ApprovalCodec.parseApprove(bag.hex("truncated")))
        assertNull(ApprovalCodec.parseApprove(bag.hex("bad_domain")))
        assertNull(ApprovalCodec.parseApprove(bag.hex("oversize")))
    }

    @Test fun gateFailsClosed() {
        val allow = ApprovalFacts(true, 1, true, bag.num("issued"), bag.num("expires"), bag.num("now"),
            true, true, true, true, true, false)
        assertEquals(ApprovalDecision.Allow, ApprovalGate.decide(allow))
        val expired = assertNotNull(ApprovalCodec.parseApprove(bag.hex("expired_challenge")))
        assertEquals(ApprovalDecision.Ignore(ApprovalOutcome.timeout), ApprovalGate.decide(
            allow.copy(issuedAt = expired.issuedAt, expiresAt = expired.expiresAt, now = bag.num("expired_now"))))
        assertEquals(ApprovalDecision.Ignore(ApprovalOutcome.locked), ApprovalGate.decide(allow.copy(postureOK = false)))
        assertEquals(ApprovalDecision.Ignore(ApprovalOutcome.noApprover), ApprovalGate.decide(allow.copy(enrolled = false)))
        assertEquals(ApprovalDecision.Ignore(ApprovalOutcome.error), ApprovalGate.decide(allow.copy(signatureOK = false)))
    }

    @Test fun framesEnrollComparisonPlistAndLogMatchTheVectors() {
        assertEquals(ApprovalOp.REQUEST, ApprovalCodec.parseFrame(bag.hex("frame_request"))?.op)
        assertTrue(assertNotNull(ApprovalCodec.parseFrame(bag.hex("frame_approve"))).body.contentEquals(bag.hex("sudo_sig")))
        assertEquals(ApprovalOp.DECLINE, ApprovalCodec.parseFrame(bag.hex("frame_decline"))?.op)
        assertNotNull(ApprovalCodec.parseEnroll(bag.hex("enroll_challenge")))
        assertTrue(ApprovalCrypto.verify(bag.hex("spki"), bag.hex("enroll_challenge"), bag.hex("enroll_sig")))
        assertEquals(bag.text("comparison"), ApprovalCompare.code(bag.hex("sudo_challenge"), bag.hex("spki")))
        val plist = String(bag.hex("plist"), Charsets.UTF_8)
        assertEquals(plist, ApprovalRecord.parse(plist)?.xml())
        val before = String(bag.hex("sudo_before"), Charsets.UTF_8)
        assertEquals(String(bag.hex("sudo_after"), Charsets.UTF_8), ApprovalSudoLocal.insert(before))
        assertEquals(String(bag.hex("sudo_removed"), Charsets.UTF_8), ApprovalSudoLocal.remove(String(bag.hex("sudo_after"), Charsets.UTF_8)))
        assertEquals(bag.text("log_line"), ApprovalLog.line(bag.hex("request_id"), "sudo", ApprovalOutcome.approved, bag.text("device"), 12))
        assertEquals("-", ApprovalLog.sanitizeDevice("sudo/bin"))
    }

    @Test fun pathAttestationPhoneAndPresentationFailClosed() {
        val root = ApprovalPathFact(0, 493, ApprovalPathKind.DIRECTORY)
        val facts = MutableList(5) { root } + ApprovalPathFact(0, 292, ApprovalPathKind.FILE)
        assertTrue(ApprovalPath.allows(facts))
        val writable = facts.toMutableList()
        writable[2] = ApprovalPathFact(501, 509, ApprovalPathKind.DIRECTORY)
        assertFalse(ApprovalPath.allows(writable))
        val auth = assertNotNull(ApprovalAttestation.parseKeyDescription(bag.hex("key_description")))
        assertTrue(ApprovalAttestation.androidMayEnroll(auth, bag.hex("digest")))
        assertFalse(ApprovalAttestation.androidMayEnroll(auth, null))
        assertFalse(ApprovalAttestation.androidMayEnroll(auth, ByteArray(32) { 1 }))
        assertFalse(ApprovalAttestation.chainTrusted(emptyList()))
        assertFalse(ApprovalAttestation.chainTrusted(listOf(byteArrayOf(0x01, 0x02))))
        assertEquals(ChainTrust.rootAbsent, ApprovalAttestation.chainResult(listOf(byteArrayOf(0x30, 0x00))))
        assertEquals(ChainTrust.malformed, ApprovalAttestation.chainResult(emptyList()))
        assertFalse(ApprovalAttestation.chainTrusted(listOf(byteArrayOf(0x30, 0x00))))
        assertFalse(ApprovalAttestation.canAdvertise())
        assertTrue(ApprovalAttestation.androidMayEnroll(auth.copy(packageName = ApprovalAttestation.debugPackageName), bag.hex("digest")))
        assertFalse(ApprovalAttestation.androidMayEnroll(auth.copy(packageName = "other.app"), bag.hex("digest")))
        val parsed = assertNotNull(ApprovalCodec.parseApprove(bag.hex("sudo_challenge")))
        val memory = ApprovalNonceMemory()
        assertTrue(ApprovalPhone.maySign(bag.num("issued"), bag.num("expires"), bag.num("now"), parsed.nonce, memory))
        assertFalse(ApprovalPhone.maySign(bag.num("issued"), bag.num("expires"), bag.num("now"), parsed.nonce, memory))
        assertTrue(ApprovalPhone.mayPresent(true, false, true, null))
        assertTrue(ApprovalPhone.mayPresent(true, false, true, false))
        assertFalse(ApprovalPhone.mayPresent(true, false, true, true))
        assertFalse(ApprovalPhone.mayPresent(true, false, false, null))
        assertFalse(ApprovalPhone.mayPresent(false, false, true, false))
        val rate = ApprovalRateLimit()
        assertTrue((0 until 6).all { rate.allow(bag.num("now")) })
        assertFalse(rate.allow(bag.num("now")))
    }

    private class Vectors(private val hexes: Map<String, ByteArray>, private val nums: Map<String, Long>, private val texts: Map<String, String>) {
        fun hex(name: String) = hexes.getValue(name)
        fun num(name: String) = nums.getValue(name)
        fun text(name: String) = texts.getValue(name)
        companion object {
            fun load(): Vectors {
                val path = System.getenv("APPROVAL_VECTORS")?.let { File(it) }
                    ?: listOf(File("../../sill/Tests/checks/approval/vectors.txt"), File("../sill/Tests/checks/approval/vectors.txt"))
                        .first { it.isFile }
                val hexes = HashMap<String, ByteArray>()
                val nums = HashMap<String, Long>()
                val texts = HashMap<String, String>()
                path.readLines().forEach { line ->
                    if (line.isEmpty()) return@forEach
                    val parts = line.split(" ", limit = 3)
                    check(parts.size == 3)
                    when (parts[0]) {
                        "hex" -> hexes[parts[1]] = parts[2].chunked(2).map { it.toInt(16).toByte() }.toByteArray()
                        "u64" -> nums[parts[1]] = parts[2].toLong()
                        "text" -> texts[parts[1]] = parts[2]
                    }
                }
                return Vectors(hexes, nums, texts)
            }
        }
    }
}
