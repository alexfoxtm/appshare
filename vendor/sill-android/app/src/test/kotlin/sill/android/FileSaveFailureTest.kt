package sill.android

import android.app.Activity
import android.app.AlertDialog
import android.content.ComponentName
import android.content.ContentProvider
import android.content.ContentValues
import android.content.IntentFilter
import android.content.pm.ProviderInfo
import android.database.Cursor
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutorService
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowContentResolver
import sill.protocol.FileReceiveSession
import sill.protocol.FileTransfer

/** A refused or failed save returns to File ready and keeps the verified file for another location. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], manifest = Config.NONE, qualifiers = "w375dp-h720dp-mdpi")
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

    @Test fun aRefusedSaveKeepsTheFileAndOpensFileReadyOnlyAfterTheMessageIsDismissed() {
        val activity = Robolectric.buildActivity(MainActivity::class.java).get().apply {
            setTheme(android.R.style.Theme_Material_NoActionBar)
        }
        val messages = mutableListOf<String>()
        val messageDialogs = mutableListOf<AlertDialog>()
        val transfer = FileTransferHost(
            activity, Handler(Looper.getMainLooper()), requestSaveCode = 1, savedInstanceState = null,
            macName = { "Fixture Mac" }, isForeground = { true }, isLocked = { false },
            tell = { message ->
                messages += message
                AlertDialog.Builder(activity).setMessage(message).setPositiveButton("OK", null).create()
                    .also { it.show(); messageDialogs += it }
            },
            updateVersion = { null }, onProgressChanged = {}, dialogPane = { null },
        )
        val staged = File.createTempFile("verified", ".pdf", activity.cacheDir).apply { writeBytes(payload) }
        try {
            set(transfer, "state", savingSession())
            set(transfer, "stagedFile", staged)
            (get(transfer, "saveGuard") as FileSaveGuard<Uri>).onPickerLaunched()
            val authority = "sill.test.save"
            registerSaveDestination(activity, authority)
            val destination = Uri.parse("content://$authority/document/1")

            transfer.onSavePickerResult(Activity.RESULT_OK, destination)

            // Let the copy worker finish, then run the callback it posted to the main thread.
            val drained = CountDownLatch(1)
            (get(transfer, "io") as ExecutorService).execute { drained.countDown() }
            assertTrue("the copy worker finished", drained.await(5, TimeUnit.SECONDS))
            shadowOf(Looper.getMainLooper()).idle()

            assertTrue("the verified file survives a refused destination", staged.exists())
            assertEquals(1, messages.size)
            assertTrue("the failure is a dialog", messageDialogs.single().isShowing)
            assertFalse(
                "File ready must not open over the failure message",
                (get(transfer, "savePromptDialog") as AlertDialog?)?.isShowing == true,
            )

            messageDialogs.single().dismiss()
            shadowOf(Looper.getMainLooper()).idle()

            assertTrue(
                "File ready opens once the failure message is dismissed",
                (get(transfer, "savePromptDialog") as AlertDialog).isShowing,
            )
        } finally {
            transfer.shutdown()
            staged.delete()
        }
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

    /** A content provider the platform recognizes as a document destination that refuses every file. */
    private fun registerSaveDestination(activity: MainActivity, authority: String) {
        val provider = RefusingSaveProvider()
        ShadowContentResolver.registerProviderInternal(authority, provider)
        val component = ComponentName(activity.packageName, RefusingSaveProvider::class.java.name)
        shadowOf(activity.packageManager).addOrUpdateProvider(ProviderInfo().apply {
            name = component.className
            packageName = component.packageName
            applicationInfo = activity.applicationInfo
            this.authority = authority
            exported = true
        })
        shadowOf(activity.packageManager).addIntentFilterForProvider(
            component, IntentFilter("android.content.action.DOCUMENTS_PROVIDER"),
        )
    }

    private class RefusingSaveProvider : ContentProvider() {
        override fun onCreate(): Boolean = true
        override fun query(
            uri: Uri, projection: Array<out String>?, selection: String?,
            selectionArgs: Array<out String>?, sortOrder: String?,
        ): Cursor? = null
        override fun getType(uri: Uri): String = "application/pdf"
        override fun insert(uri: Uri, values: ContentValues?): Uri? = null
        override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int = 0
        override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?): Int = 0
        override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor =
            throw SecurityException("destination refused the file")
    }

    private fun set(target: Any, name: String, value: Any?) {
        target.javaClass.getDeclaredField(name).apply { isAccessible = true }.set(target, value)
    }

    private fun get(target: Any, name: String): Any? =
        target.javaClass.getDeclaredField(name).apply { isAccessible = true }.get(target)
}
