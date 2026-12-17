package sill.protocol

import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** The Galaxy side of the six-digit comparison, against the Swift vectors and a stand-in Mac door. */
class PairingCompareTest {
    private val fpMac = Crypto.sha256("mac".toByteArray())

    // Pairing.swift's checks: proof_M for the code path and the QR path.
    private val codeM = B64u.decode("-7kvSKdxvtpIFaXurKP96UhSogAKaaVG2BG72kIQK2g")!!
    private val qrM = B64u.decode("qmPMlyFxTkSyp1DrNlbTuEf-JUcsJX7eNopZcfIGrBg")!!

    @Test fun sixDigitsMatchTheMac() {
        assertEquals("396987", PairingCompareCode.code(codeM))
        assertEquals("679739", PairingCompareCode.code(qrM))
        val k = hex("ee43a926de24b62256f8cf091037fab7a7d869c0d01cf665f66a867ee13ffa83")
        val fpDev = Crypto.sha256("device".toByteArray())
        assertEquals(B64u.encode(codeM), B64u.encode(PairingProof.macProof(k, fpMac, fpDev)))
        repeat(100) { assertTrue(PairingCompareCode.code(Crypto.randomBytes(32)).matches(Regex("[0-9]{6}"))) }
    }

    @Test fun tilesGroupInThrees() {
        assertEquals(listOf("396", "987"), PairingCompareCode.tileGroups("396987"))
        assertEquals(listOf("12", "34", "5"), PairingCompareCode.tileGroups("12345", 2))
    }

    @Test fun compareIsAskedOnlyWhenShown() {
        assertEquals(true, Pairing.requestMap("code", "p", "Galaxy", null, compare = true)["compare"])
        assertFalse("compare" in Pairing.requestMap("code", "p", "Galaxy", null))
    }

    @Test fun codesMatchSendsTheAnswerOnTheSameConnectionThenSaves() {
        val identity = DeviceIdentity.generate()
        val key = ByteArray(32) { 7 }
        val proofM = PairingProof.macProof(key, fpMac, identity.fingerprint)
        ServerSocket(0).use { door ->
            val seen = CompletableFuture<List<Map<String, Any?>>>()
            thread {
                door.accept().use { c ->
                    val reader = MessageReader(c.getInputStream())
                    val request = Json.parseObject(reader.next()!!.payload)!!
                    val answer = reader.next()!!
                    assertEquals(Kind.PAIR_REQUEST, answer.kind)
                    seen.complete(listOf(request, Json.parseObject(answer.payload)!!))
                    c.getOutputStream().write(Wire.encodeJson(Kind.PAIR_RESULT, linkedMapOf(
                        "ok" to true, "proof" to B64u.encode(proofM), "macID" to MacId.make(fpMac), "name" to "Studio",
                        "compared" to true)))
                }
            }
            var shown: PairComparison? = null
            val (mac, result) = Socket("127.0.0.1", door.localPort).use { s ->
                Pairing.prove(s, "code", key, fpMac, identity, "Galaxy", null) { line -> shown = line; line.accept(); line.accept() }
            }
            val (request, answer) = seen.get(5, TimeUnit.SECONDS)
            assertEquals(true, request["compare"])
            assertEquals(mapOf<String, Any?>("v" to 1L, "accepted" to true), answer.mapValues { (_, v) -> if (v is Number) v.toLong() else v })
            assertEquals(PairingCompareCode.code(proofM), shown!!.code)
            assertTrue(result.compared)
            assertNotNull(mac)
            assertEquals("Studio", mac.name)
        }
    }

    @Test fun dontMatchClosesTheConnectionAndSavesNothing() {
        val identity = DeviceIdentity.generate()
        ServerSocket(0).use { door ->
            val closedBeforeAnswer = CompletableFuture<Boolean>()
            thread {
                door.accept().use { c ->
                    val reader = MessageReader(c.getInputStream())
                    reader.next()
                    closedBeforeAnswer.complete(runCatching { reader.next() }.getOrNull() == null)
                }
            }
            Socket("127.0.0.1", door.localPort).use { s ->
                assertFailsWith<Pairing.Declined> {
                    Pairing.prove(s, "qr", ByteArray(16) { 3 }, fpMac, identity, "Galaxy", null) { line -> thread { line.decline() } }
                }
            }
            assertTrue(closedBeforeAnswer.get(5, TimeUnit.SECONDS))
        }
    }

    /**
     * Review round 1: Codes Match, then the Mac's compared grant arrives, then Don't Match is
     * tapped while its decline worker never gets to run. Nothing is kept. Without the tap the same
     * grant is kept, and a tap after that is too late to count.
     */
    @Test fun dontMatchAfterCodesMatchSavesNothingEvenWhenTheGrantArrivesFirst() {
        val identity = DeviceIdentity.generate()
        val key = ByteArray(32) { 9 }
        val proofM = PairingProof.macProof(key, fpMac, identity.fingerprint)
        fun grantingDoor(door: ServerSocket) = thread {
            door.accept().use { c ->
                val reader = MessageReader(c.getInputStream())
                reader.next()
                reader.next()   // Codes Match
                c.getOutputStream().write(Wire.encodeJson(Kind.PAIR_RESULT, linkedMapOf(
                    "ok" to true, "proof" to B64u.encode(proofM), "macID" to MacId.make(fpMac), "name" to "Studio",
                    "compared" to true)))
            }
        }
        fun pair(door: ServerSocket, tap: (PairComparison) -> Unit, granted: (PairedMac?) -> Unit): PairedMac? {
            var shown: PairComparison? = null
            val (mac, _) = Pairing.withComparison(
                attempt = { compare ->
                    Socket("127.0.0.1", door.localPort).use { s ->
                        Pairing.prove(s, "code", key, fpMac, identity, "Galaxy", null, compare)
                    }.also { granted(it.first) }
                },
                show = { line -> shown = line; line.accept() },
                end = {},
                // The tap is handled on the main thread before the sheet's end; its worker never runs.
                onMain = { block -> tap(shown!!); block() },
            )
            return mac
        }

        ServerSocket(0).use { door ->
            grantingDoor(door)
            var grant: PairedMac? = null
            var line: PairComparison? = null
            assertFailsWith<Pairing.Declined> {
                pair(door, tap = { l -> line = l; assertTrue(l.refuse()) }, granted = { grant = it })
            }
            assertNotNull(grant)          // the grant really won the race
            assertTrue(line!!.accepted)
            assertTrue(line!!.declined)
        }

        ServerSocket(0).use { door ->
            grantingDoor(door)
            var line: PairComparison? = null
            val mac = pair(door, tap = { l -> line = l }, granted = {})
            assertNotNull(mac)
            assertEquals("Studio", mac.name)
            assertFalse(line!!.refuse())
            assertFalse(line!!.declined)
        }
    }

    @Test fun aComparedGrantThisPersonNeverAcceptedSavesNothing() {
        val compared = PairResult(mapOf("ok" to true, "compared" to true))
        val plain = PairResult(mapOf("ok" to true))
        val line = PairComparison("123456", java.io.ByteArrayOutputStream(), java.io.Closeable {})
        assertFailsWith<Pairing.Declined> { Pairing.settle(compared, line, "qr") { error("saved") } }
        assertFailsWith<Pairing.Declined> { Pairing.settle(compared, null, "qr") { error("saved") } }
        assertNull(Pairing.settle(plain, null, "qr") { null })
        line.decline()
        line.accept()
        assertFalse(line.accepted)
        assertFailsWith<Pairing.Declined> { Pairing.settle(plain, line, "qr") { error("saved") } }
    }

    @Test fun aTypedCodeIsSavedOnlyAfterBothPeopleCompared() {
        val compared = PairResult(mapOf("ok" to true, "compared" to true))
        val plain = PairResult(mapOf("ok" to true))
        // Six digits can be ground from an intercepted proof: a Mac that did not compare saves nothing.
        val e = assertFailsWith<Pairing.Failed> { Pairing.settle(plain, null, "code") { error("saved") } }
        assertEquals(Pairing.UNCOMPARED, e.message)
        val accepted = PairComparison("123456", java.io.ByteArrayOutputStream(), java.io.Closeable {})
        accepted.accept()
        val saved = PairedMac(macID = "m", name = "Studio", fingerprint = ByteArray(32), recognitionKey = null)
        assertEquals(saved, Pairing.settle(compared, accepted, "code") { saved })
        assertTrue(PairingCompareCode.deviceMaySave("qr", false))
        assertFalse(PairingCompareCode.deviceMaySave("code", false))
        assertTrue(PairingCompareCode.deviceMaySave("code", true))
    }
}
