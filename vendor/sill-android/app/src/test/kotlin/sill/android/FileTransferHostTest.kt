package sill.android

import android.app.Activity
import android.app.AlertDialog
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.MotionEvent
import android.view.ViewGroup
import android.widget.Button
import androidx.core.view.descendants
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutorService
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import sill.protocol.FileReceiveSession
import sill.protocol.FileTransfer

/** File ready sheet: Back and a scrim tap keep the verified file; only Discard deletes it. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], manifest = Config.NONE, qualifiers = "w375dp-h720dp-mdpi")
class FileTransferHostTest {
    private val transferId = "11111111-2222-4333-8444-555555555555"

    @Test
    fun backAndOutsideTapKeepVerifiedFileUntilDiscard() {
        val activity = Robolectric.buildActivity(Activity::class.java).setup().get()
        val main = Handler(Looper.getMainLooper())
        val host = FileTransferHost(
            activity, main, requestSaveCode = 41, savedInstanceState = null,
            macName = { "Fixture Mac" }, isForeground = { true }, isLocked = { false },
            tell = { null }, updateVersion = { null }, onProgressChanged = {}, dialogPane = { null },
        )
        val io = get(host, "io") as ExecutorService
        drain(io)

        val bytes = "hello".toByteArray()
        val sha = MessageDigest.getInstance("SHA-256").digest(bytes)
            .joinToString("") { b -> (b.toInt() and 0xFF).toString(16).padStart(2, '0') }
        val offer = FileTransfer.Offer(transferId, "note.txt", bytes.size.toLong(), sha, "text/plain")
        val receiver = get(host, "state") as FileReceiveSession
        receiver.onOffer(offer, paired = true, foreground = true, locked = false, nowMs = 1_000L)
        receiver.accept(offer.id, 1_000L)
        receiver.onChunk(FileTransfer.Chunk(offer.id, 0L, bytes), 1_000L)
        val verified = receiver.noteChunkStaged(offer.id, bytes.size.toLong(), sha, 1_000L)
        assertTrue(verified.outgoing.any { it is FileTransfer.Message.CompleteMsg })
        assertTrue(receiver.phase is FileReceiveSession.Phase.Verified)

        val staged = File(File(activity.cacheDir, "file-transfer-staging"), "incoming-${offer.id}.tmp")
        assertTrue(staged.parentFile!!.mkdirs() || staged.parentFile!!.isDirectory)
        staged.writeBytes(bytes)
        set(host, "stagedFile", staged)

        host.onResume()
        shadowOf(Looper.getMainLooper()).idle()
        val dialog = get(host, "savePromptDialog") as AlertDialog
        assertTrue(dialog.isShowing)
        assertFalse("Back must not cancel File ready", shadowOf(dialog).isCancelable)
        assertFalse("A scrim tap must not cancel File ready", shadowOf(dialog).isCancelableOnTouchOutside)
        assertNull(shadowOf(dialog).getOnCancelListener())

        dialog.onBackPressed()
        shadowOf(Looper.getMainLooper()).idle()
        assertTrue("Back leaves the File ready sheet up", dialog.isShowing)
        val now = SystemClock.uptimeMillis()
        val scrimTap = MotionEvent.obtain(now, now, MotionEvent.ACTION_DOWN, -100f, -100f, 0)
        val handled = try {
            dialog.onTouchEvent(scrimTap)
        } finally {
            scrimTap.recycle()
        }
        shadowOf(Looper.getMainLooper()).idle()
        assertFalse("A scrim tap is ignored", handled)
        assertTrue("Outside tap leaves the File ready sheet up", dialog.isShowing)
        assertTrue("Outside tap keeps the verified staged file", staged.exists())
        assertTrue(receiver.phase is FileReceiveSession.Phase.Verified)

        val discard = (dialog.window!!.decorView as ViewGroup).descendants
            .filterIsInstance<Button>().single { it.text.toString() == "Discard" }
        assertTrue(discard.performClick())
        shadowOf(Looper.getMainLooper()).idle()
        drain(io)
        assertFalse(dialog.isShowing)
        assertTrue(receiver.phase is FileReceiveSession.Phase.Idle)
        assertFalse("Discard deletes the staged file", staged.exists())
    }

    private fun drain(io: ExecutorService) {
        val done = CountDownLatch(1)
        io.execute { done.countDown() }
        assertTrue("staging worker finished", done.await(5, TimeUnit.SECONDS))
    }

    private fun set(target: Any, name: String, value: Any?) {
        target.javaClass.getDeclaredField(name).apply { isAccessible = true }.set(target, value)
    }

    private fun get(target: Any, name: String): Any? =
        target.javaClass.getDeclaredField(name).apply { isAccessible = true }.get(target)
}
