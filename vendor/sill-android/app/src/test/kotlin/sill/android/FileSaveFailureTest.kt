package sill.android

import java.security.MessageDigest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.FileReceiveSession
import sill.protocol.FileTransfer

/** A refused or failed save returns to File ready and keeps the verified file for another location. */
class FileSaveFailureTest {
    private val id = "11111111-2222-4333-8444-555555555555"
    private val payload = "verified bytes".toByteArray()
    private val offer = FileTransfer.Offer(id, "report.pdf", payload.size.toLong(), sha256(payload), "application/pdf")

    @Test fun refusedAndFailedCopiesReturnToVerifiedAndKeepTheFileForAnotherLocation() {
        for (outcome in listOf(FileSaveGuard.CopyOutcome.PROVIDER_REFUSED, FileSaveGuard.CopyOutcome.IO_ERROR)) {
            assertTrue("$outcome keeps the verified file", outcome.keepsVerifiedFile)
            val session = savingSession()
            assertTrue("$outcome returns Saving → Verified", session.failSaving(id))
            assertTrue(session.phase is FileReceiveSession.Phase.Verified)
            // Discard from the retry prompt still deletes the staged file.
            assertTrue(session.cancelActive().deleteStaging)
        }
        assertFalse(FileSaveGuard.CopyOutcome.SUCCESS.keepsVerifiedFile)
        assertFalse(FileSaveGuard.CopyOutcome.CANCELLED.keepsVerifiedFile)
    }

    @Test fun aSuccessfulSaveEndsTheTransferAndDeletesTheFile() {
        val session = savingSession()
        assertTrue(session.finishSaving(id).deleteStaging)
        assertEquals(FileReceiveSession.Phase.Idle, session.phase)
    }

    private fun savingSession(): FileReceiveSession {
        val session = FileReceiveSession()
        session.onOffer(offer, paired = true, foreground = true, locked = false, nowMs = 0L)
        session.accept(id, nowMs = 1L)
        session.onChunk(FileTransfer.Chunk(id, 0L, payload), nowMs = 2L)
        session.noteChunkStaged(id, payload.size.toLong(), offer.sha256, nowMs = 3L)
        assertTrue(session.beginSaving(id))
        return session
    }

    private fun sha256(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
}
