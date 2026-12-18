package sill.android

import android.app.Activity
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutorService
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import sill.protocol.FileReceiveSession
import sill.protocol.FileTransfer

/** Recreation during save keeps the verified file and explains that it was not saved. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], manifest = Config.NONE, qualifiers = "w375dp-h720dp-mdpi")
class FileTransferRecreateTest {
    private val transferId = "11111111-2222-4333-8444-555555555555"
    private val payload = "verified bytes".toByteArray()
    private val sha = MessageDigest.getInstance("SHA-256").digest(payload)
        .joinToString("") { b -> (b.toInt() and 0xFF).toString(16).padStart(2, '0') }
    private val offer = FileTransfer.Offer(transferId, "report.pdf", payload.size.toLong(), sha, "application/pdf")
    private val expectedLost = "report.pdf wasn’t saved and needs to be sent again from Fixture Mac."

    @Test
    fun cancelledOrphanPickerResultAfterRecreationReportsTheLostFile() {
        val activity = Robolectric.buildActivity(Activity::class.java).setup().get()
        val saved = savedSavingState(activity)
        val staged = stagingFile(activity)
        assertTrue(staged.exists())

        val messages = mutableListOf<String>()
        val recreated = host(activity, saved, messages)
        drain(get(recreated, "io") as ExecutorService)
        assertTrue("recreation keeps the verified staging file", staged.exists())

        recreated.onSavePickerResult(Activity.RESULT_CANCELED, null)
        assertEquals(listOf(expectedLost), messages)
        assertTrue("cancelled picker leaves the verified staging file", staged.exists())
    }

    @Test
    fun chosenOrphanPickerResultAfterRecreationReportsTheLostFileAndCleansDestination() {
        val activity = Robolectric.buildActivity(Activity::class.java).setup().get()
        val saved = savedSavingState(activity)
        val staged = stagingFile(activity)
        assertTrue(staged.exists())

        val messages = mutableListOf<String>()
        val recreated = host(activity, saved, messages)
        drain(get(recreated, "io") as ExecutorService)
        val uri = Uri.parse("content://com.android.externalstorage.documents/document/primary%3ADownload%2Freport.pdf")

        recreated.onSavePickerResult(Activity.RESULT_OK, uri)
        drain(get(recreated, "io") as ExecutorService)
        assertEquals(listOf(expectedLost), messages)
        assertTrue("recreation keeps the verified staging file", staged.exists())
    }

    @Test
    fun shutdownWhileSavingWithoutConfigChangeKeepsTheVerifiedFile() {
        val activity = Robolectric.buildActivity(Activity::class.java).setup().get()
        assertEquals("destroy is not a configuration change", false, activity.isChangingConfigurations)

        val first = host(activity, null, mutableListOf())
        val io = get(first, "io") as ExecutorService
        drain(io)
        val receiver = get(first, "state") as FileReceiveSession
        verified(receiver)
        assertTrue(receiver.beginSaving(offer.id))
        (get(first, "saveGuard") as FileSaveGuard<Uri>).onPickerLaunched()
        val staged = stagingFile(activity)
        set(first, "stagedFile", staged)
        val saved = Bundle().also { first.onSaveInstanceState(it) }

        first.shutdown()
        assertTrue("shutdown cleanup finished", io.awaitTermination(5, TimeUnit.SECONDS))
        assertTrue("shutdown keeps the verified staging file", staged.exists())

        val messages = mutableListOf<String>()
        val recreated = host(activity, saved, messages)
        val recreatedIo = get(recreated, "io") as ExecutorService
        drain(recreatedIo)
        assertTrue("replacement host keeps the verified staging file", staged.exists())

        recreated.onSavePickerResult(Activity.RESULT_CANCELED, null)
        assertEquals(listOf(expectedLost), messages)
        assertTrue("picker result leaves the verified staging file", staged.exists())
    }

    @Test
    fun recreatedFileReadyReportsTheLostFileWithoutAPickerResult() {
        val activity = Robolectric.buildActivity(Activity::class.java).setup().get()
        val first = host(activity, null, mutableListOf())
        val io = get(first, "io") as ExecutorService
        drain(io)
        val receiver = get(first, "state") as FileReceiveSession
        verified(receiver)
        val staged = stagingFile(activity)
        set(first, "stagedFile", staged)
        val saved = Bundle()
        first.onSaveInstanceState(saved)

        val messages = mutableListOf<String>()
        val recreated = host(activity, saved, messages)
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(listOf(expectedLost), messages)
        assertTrue(staged.exists())
    }

    private fun savedSavingState(activity: Activity): Bundle {
        val first = host(activity, null, mutableListOf())
        val io = get(first, "io") as ExecutorService
        drain(io)
        val receiver = get(first, "state") as FileReceiveSession
        verified(receiver)
        assertTrue(receiver.beginSaving(offer.id))
        (get(first, "saveGuard") as FileSaveGuard<Uri>).onPickerLaunched()
        val staged = stagingFile(activity)
        set(first, "stagedFile", staged)
        return Bundle().also { first.onSaveInstanceState(it) }
    }

    private fun verified(receiver: FileReceiveSession) {
        receiver.onOffer(offer, paired = true, foreground = true, locked = false, nowMs = 1_000L)
        receiver.accept(offer.id, 1_000L)
        receiver.onChunk(FileTransfer.Chunk(offer.id, 0L, payload), 1_000L)
        receiver.noteChunkStaged(offer.id, payload.size.toLong(), sha, 1_000L)
        assertTrue(receiver.phase is FileReceiveSession.Phase.Verified)
    }

    private fun stagingFile(activity: Activity): File {
        val staged = File(File(activity.cacheDir, "file-transfer-staging"), "incoming-$transferId.tmp")
        assertTrue(staged.parentFile!!.mkdirs() || staged.parentFile!!.isDirectory)
        staged.writeBytes(payload)
        return staged
    }

    private fun host(activity: Activity, saved: Bundle?, messages: MutableList<String>): FileTransferHost =
        FileTransferHost(
            activity,
            Handler(Looper.getMainLooper()),
            requestSaveCode = 41,
            savedInstanceState = saved,
            macName = { "Fixture Mac" },
            isForeground = { true },
            isLocked = { false },
            tell = { message ->
                messages.add(message)
                null
            },
            updateVersion = { null },
            onProgressChanged = {},
            dialogPane = { null },
        )

    private fun drain(io: ExecutorService) {
        val done = CountDownLatch(1)
        io.execute { done.countDown() }
        assertTrue("worker finished", done.await(5, TimeUnit.SECONDS))
    }

    private fun set(target: Any, name: String, value: Any?) {
        target.javaClass.getDeclaredField(name).apply { isAccessible = true }.set(target, value)
    }

    private fun get(target: Any, name: String): Any? =
        target.javaClass.getDeclaredField(name).apply { isAccessible = true }.get(target)
}
