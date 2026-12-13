package sill.android

import android.system.ErrnoException
import android.system.OsConstants
import java.io.IOException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** Focused lifecycle, ownership, and cleanup fencing checks for Android save-picker copies. */
class FileSaveGuardTest {
    private val transferId = "11111111-2222-4333-8444-555555555555"
    private val createdUri = "content://com.android.externalstorage.documents/document/primary%3ADownload%2Freport.pdf"

    @Test fun mainPickerCancelRetriesAndCommittedCopyIsNeverDeleted() {
        val guard = FileSaveGuard<String>()
        assertFalse(guard.pickerPending)

        // First picker launch is cancelled by the user: ownership consumed, no active copy started.
        guard.onPickerLaunched()
        assertTrue(guard.pickerPending)
        assertTrue(guard.consumePickerResult())
        assertFalse(guard.pickerPending)
        assertFalse(guard.hasActiveCopy)

        // Retry launch succeeds, copies cleanly on worker, and commits on main.
        guard.onPickerLaunched()
        assertTrue(guard.consumePickerResult())
        val (copy, superseded) = guard.beginCopy(transferId, createdUri)
        assertNull(superseded)
        assertTrue(guard.hasActiveCopy)
        assertTrue(copy.isRunning)

        assertTrue(guard.markCopyFinishedOnWorker(copy))
        assertTrue(guard.commitOnMain(copy))
        assertFalse(guard.hasActiveCopy)

        // Subsequent shutdown/revoke/cancel never returns a committed user document for deletion.
        assertNull(guard.cancelActiveCopy())
        assertFalse(guard.commitOnMain(copy))
    }

    @Test fun failureOrphanLateCancelAndUnownedResultStayFenced() {
        // Unowned picker result (no picker launched by this host) must never authorize cleanup.
        val unowned = FileSaveGuard<String>()
        assertFalse(unowned.consumePickerResult())

        // Restored pickerPending after Activity recreation or process-bounce authorizes orphan cleanup once.
        val recreated = FileSaveGuard<String>(restoredPickerPending = true)
        assertTrue(recreated.pickerPending)
        assertTrue(recreated.consumePickerResult())
        assertFalse(recreated.consumePickerResult())

        // Cancel during RUNNING flips isRunning false so worker closes stream and deletes document itself.
        val duringRun = FileSaveGuard<String>()
        val (runningCopy, _) = duringRun.beginCopy(transferId, createdUri)
        assertNull("worker owns deletion while RUNNING", duringRun.cancelActiveCopy())
        assertFalse(runningCopy.isRunning)
        assertFalse(duringRun.markCopyFinishedOnWorker(runningCopy))
        assertFalse(duringRun.commitOnMain(runningCopy))

        // Cancel during COPY_DONE (after worker closed stream, before main commit) returns URI for
        // off-UI-thread deletion and blocks the late main commit.
        val lateCancel = FileSaveGuard<String>()
        val (doneCopy, _) = lateCancel.beginCopy(transferId, createdUri)
        assertTrue(lateCancel.markCopyFinishedOnWorker(doneCopy))
        assertEquals(createdUri, lateCancel.cancelActiveCopy())
        assertFalse(lateCancel.commitOnMain(doneCopy))
        assertNull(lateCancel.cancelActiveCopy())
    }
}

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], manifest = Config.NONE)
class FileSaveFailureTest {
    @Test fun saveErrorsUseTheSharedReasonsAndSentences() {
        val errors = mapOf(
            IOException(ErrnoException("write", OsConstants.ENOSPC)) to "noRoom",
            IOException(ErrnoException("close", OsConstants.EDQUOT)) to "noRoom",
            SecurityException() to "cantSave",
            IOException() to "cantSave",
        )
        val sentences = mapOf(
            "noRoom" to "That folder doesn’t have enough free space. Free some space, or choose another.",
            "cantSave" to "Couldn’t save in that folder. Choose one you can write to, such as Downloads.",
        )
        for ((error, reason) in errors) {
            val outcome = FileSaveGuard.CopyOutcome.fromException(error)
            assertEquals(reason, outcome.reason)
            assertEquals(sentences.getValue(reason), outcome.sentence)
        }
    }
}
