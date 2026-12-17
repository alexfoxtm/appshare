package sill.protocol

import java.io.File
import java.io.FileOutputStream
import java.nio.file.Files
import java.security.MessageDigest
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class FileTransferTest {
    private val validId = "11111111-2222-4333-8444-555555555555"
    private val otherId = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"

    @Test fun mainPipelinedTransferRoundTripsAndVerifiesSha256() {
        // Capability negotiation: advertised only when paired.
        val pairedHello = Payloads.hello("0.6.2", "10", "Galaxy Fold", fileReceive = true)
        val unpairedHello = Payloads.hello("0.6.2", "10", "Galaxy Fold", fileReceive = false)
        assertEquals(FileTransfer.GENERATION, pairedHello["fileReceive"])
        assertFalse(unpairedHello.containsKey("fileReceive"))

        // Disposable fixture > 256 KiB (5 chunks) to verify pipelined windowing + SHA-256.
        val payload = ByteArray(300 * 1024) { i -> ((i * 31 + 7) and 0xFF).toByte() }
        val expectedSha = sha256Hex(payload)
        val offer = FileTransfer.Offer(validId, "quarterly-report.pdf", payload.size.toLong(), expectedSha, "application/pdf")

        // Round-trip all control and binary chunk wire messages.
        val parsedOffer = assertIs<FileTransfer.Message.OfferMsg>(FileTransfer.parse(assertNotNull(FileTransfer.encode(FileTransfer.Message.OfferMsg(offer)))))
        assertEquals(offer, parsedOffer.offer)

        val receiver = FileReceiveSession()
        val offerEffect = receiver.onOffer(offer, paired = true, foreground = true, locked = false, nowMs = 1_000L)
        assertTrue(offerEffect.outgoing.isEmpty())
        assertIs<FileReceiveSession.Phase.Offered>(receiver.phase)

        val acceptEffect = receiver.accept(validId, nowMs = 1_100L)
        assertEquals(1, acceptEffect.outgoing.size)
        val acceptWire = assertNotNull(FileTransfer.encode(acceptEffect.outgoing.single()))
        val parsedAccept = assertIs<FileTransfer.Message.AcceptMsg>(FileTransfer.parse(acceptWire))
        assertEquals(FileTransfer.MAX_WINDOW_BYTES, parsedAccept.accept.window)
        assertIs<FileReceiveSession.Phase.Receiving>(receiver.phase)

        val tempDir = Files.createTempDirectory("appshare-ft-main-").toFile()
        val stagingFile = File(tempDir, "incoming-$validId.tmp")
        try {
            val digest = MessageDigest.getInstance("SHA-256")
            var written = 0L

            // Queue 4 full 64 KiB chunks in flight before staging (exact 256 KiB window).
            val pipelined = ArrayList<FileTransfer.Chunk>()
            for (index in 0 until 4) {
                val start = index * FileTransfer.CHUNK_SIZE
                val bytes = payload.copyOfRange(start, start + FileTransfer.CHUNK_SIZE)
                val chunkMsg = FileTransfer.Message.ChunkMsg(FileTransfer.Chunk(validId, start.toLong(), bytes))
                val decoded = assertIs<FileTransfer.Message.ChunkMsg>(FileTransfer.parse(assertNotNull(FileTransfer.encode(chunkMsg))))
                val effect = receiver.onChunk(decoded.chunk, nowMs = 1_200L + index)
                assertTrue(effect.outgoing.isEmpty())
                assertFalse(effect.deleteStaging)
                pipelined.add(assertNotNull(effect.stageChunk))
            }

            FileOutputStream(stagingFile).use { out ->
                // Stage first 4 chunks and verify monotonic Ack messages.
                for ((idx, chunk) in pipelined.withIndex()) {
                    out.write(chunk.data)
                    digest.update(chunk.data)
                    written += chunk.data.size.toLong()
                    val staged = receiver.noteChunkStaged(validId, written, null, nowMs = 1_300L + idx)
                    assertFalse(staged.deleteStaging)
                    val ackWire = assertNotNull(FileTransfer.encode(staged.outgoing.single()))
                    val ack = assertIs<FileTransfer.Message.AckMsg>(FileTransfer.parse(ackWire))
                    assertEquals(written, ack.ack.received)
                }

                // 5th (final) chunk completes the transfer and verifies SHA-256.
                val tailStart = 4 * FileTransfer.CHUNK_SIZE
                val tail = payload.copyOfRange(tailStart, payload.size)
                val tailEffect = receiver.onChunk(FileTransfer.Chunk(validId, tailStart.toLong(), tail), nowMs = 1_400L)
                val stagedTail = assertNotNull(tailEffect.stageChunk)
                out.write(stagedTail.data)
                digest.update(stagedTail.data)
                written += stagedTail.data.size.toLong()
            }

            val completeEffect = receiver.noteChunkStaged(validId, written, sha256Hex(stagingFile.readBytes()), nowMs = 1_500L)
            assertFalse(completeEffect.deleteStaging)
            assertEquals(2, completeEffect.outgoing.size)
            assertIs<FileTransfer.Message.AckMsg>(completeEffect.outgoing[0])
            val completeWire = assertNotNull(FileTransfer.encode(completeEffect.outgoing[1]))
            val complete = assertIs<FileTransfer.Message.CompleteMsg>(FileTransfer.parse(completeWire))
            assertTrue(complete.complete.verified)
            assertIs<FileReceiveSession.Phase.Verified>(receiver.phase)
            assertContentEquals(payload, stagingFile.readBytes())

            // Launching system save picker moves to Saving; backgrounding during picker keeps staged file.
            assertTrue(receiver.beginSaving(validId))
            assertIs<FileReceiveSession.Phase.Saving>(receiver.phase)
            val bgDuringPicker = receiver.onBackground()
            assertFalse(bgDuringPicker.deleteStaging)
            assertTrue(bgDuringPicker.outgoing.isEmpty())
            assertIs<FileReceiveSession.Phase.Saving>(receiver.phase)

            // Cancelling the picker returns Saving → Verified so the user can retry Save… without retransfer.
            assertTrue(receiver.cancelSaving(validId))
            assertIs<FileReceiveSession.Phase.Verified>(receiver.phase)
            assertTrue(stagingFile.exists())

            // Re-opening the save picker and completing it requests staging cleanup and returns to Idle.
            assertTrue(receiver.beginSaving(validId))
            assertIs<FileReceiveSession.Phase.Saving>(receiver.phase)
            val finish = receiver.finishSaving(validId)
            assertTrue(finish.deleteStaging)
            assertEquals(FileReceiveSession.Phase.Idle, receiver.phase)
        } finally {
            stagingFile.delete()
            tempDir.delete()
        }
    }

    @Test fun failureRejectsTamperedOrUnsafeTransferAndCleansUp() {
        val validSha = sha256Hex("hello".toByteArray())

        // Reject unsafe filenames and malformed MIME types.
        assertFalse(FileTransfer.isValidFileName("../escape.txt"))
        assertFalse(FileTransfer.isValidFileName("dir/file.txt"))
        assertFalse(FileTransfer.isValidFileName("a\u202Eb.txt"))
        assertNull(FileTransfer.encode(FileTransfer.Message.OfferMsg(
            FileTransfer.Offer(validId, "note.txt", 5L, validSha, "not a mime"),
        )))

        // Backgrounded or locked offers are refused cleanly without entering Offered.
        val receiver = FileReceiveSession()
        val offer = FileTransfer.Offer(validId, "note.txt", 5L, validSha, "text/plain")
        val bgOffer = receiver.onOffer(offer, paired = true, foreground = false, locked = false, nowMs = 100L)
        assertEquals(FileTransfer.REASON_BACKGROUND, assertIs<FileTransfer.Message.CancelMsg>(bgOffer.outgoing.single()).cancel.reason)
        assertEquals(FileReceiveSession.Phase.Idle, receiver.phase)

        val lockedOffer = receiver.onOffer(offer, paired = true, foreground = true, locked = true, nowMs = 100L)
        assertEquals(FileTransfer.REASON_LOCKED, assertIs<FileTransfer.Message.CancelMsg>(lockedOffer.outgoing.single()).cancel.reason)

        // Concurrent offer while busy is rejected with REASON_BUSY.
        receiver.onOffer(offer, paired = true, foreground = true, locked = false, nowMs = 200L)
        val busy = receiver.onOffer(offer.copy(id = otherId), paired = true, foreground = true, locked = false, nowMs = 210L)
        assertEquals(FileTransfer.REASON_BUSY, assertIs<FileTransfer.Message.CancelMsg>(busy.outgoing.single()).cancel.reason)

        // SHA-256 mismatch at EOF cancels and requests staging deletion.
        receiver.accept(validId, nowMs = 220L)
        assertNotNull(receiver.onChunk(FileTransfer.Chunk(validId, 0L, "hallo".toByteArray()), nowMs = 230L).stageChunk)
        val mismatch = receiver.noteChunkStaged(validId, 5L, sha256Hex("hallo".toByteArray()), nowMs = 240L)
        assertTrue(mismatch.deleteStaging)
        assertEquals(FileTransfer.REASON_HASH_MISMATCH, assertIs<FileTransfer.Message.CancelMsg>(mismatch.outgoing.single()).cancel.reason)
        assertEquals(FileReceiveSession.Phase.Idle, receiver.phase)

        // Out-of-order offset cancels and deletes staging.
        receiver.onOffer(offer, paired = true, foreground = true, locked = false, nowMs = 300L)
        receiver.accept(validId, nowMs = 310L)
        val badOffset = receiver.onChunk(FileTransfer.Chunk(validId, 2L, "llo".toByteArray()), nowMs = 320L)
        assertTrue(badOffset.deleteStaging)
        assertEquals(FileTransfer.REASON_INVALID, assertIs<FileTransfer.Message.CancelMsg>(badOffset.outgoing.single()).cancel.reason)
        assertEquals(FileReceiveSession.Phase.Idle, receiver.phase)

        // Revocation deletes staging even after verification/during saving, and cancelSaving cannot revive Verified.
        receiver.onOffer(offer, paired = true, foreground = true, locked = false, nowMs = 400L)
        receiver.accept(validId, nowMs = 410L)
        receiver.onChunk(FileTransfer.Chunk(validId, 0L, "hello".toByteArray()), nowMs = 420L)
        receiver.noteChunkStaged(validId, 5L, validSha, nowMs = 430L)
        assertTrue(receiver.beginSaving(validId))
        val revoked = receiver.onDisconnect(revoked = true)
        assertTrue(revoked.deleteStaging)
        assertEquals(FileReceiveSession.Phase.Idle, receiver.phase)
        assertFalse(receiver.cancelSaving(validId))
        assertEquals(FileReceiveSession.Phase.Idle, receiver.phase)
    }

    private fun sha256Hex(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
}
