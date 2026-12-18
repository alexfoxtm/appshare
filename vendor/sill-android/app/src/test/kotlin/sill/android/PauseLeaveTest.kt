package sill.android

import android.app.AlertDialog
import android.os.Handler
import android.os.Looper
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import sill.protocol.DeviceIdentity
import sill.protocol.FileReceiveSession
import sill.protocol.FileTransfer
import sill.protocol.Session
import sill.protocol.SessionListener
import sill.protocol.Target

/** Split screen and pop-up pause while visible; only onStop performs the leave work. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], manifest = Config.NONE, qualifiers = "w375dp-h720dp-mdpi")
class PauseLeaveTest {
    private val transferId = "11111111-2222-4333-8444-555555555555"
    private val updateId = "22222222-3333-4444-8555-666666666666"

    @Test
    fun pauseKeepsVisibleWorkAndStopLeaves() {
        val activity = Robolectric.buildActivity(MainActivity::class.java).get().apply {
            setTheme(android.R.style.Theme_Material_NoActionBar)
        }
        val soundCheck = AlertDialog.Builder(activity).setTitle("Sound Check").create().also { it.show() }
        val quitConfirm = AlertDialog.Builder(activity).setTitle("Quit App").create().also { it.show() }
        set(activity, "soundCheckDialog", soundCheck)
        set(activity, "quitDialog", quitConfirm)
        set(activity, "quitForegroundEpoch", 7)
        set(activity, "signInForeground", true)
        set(activity, "audioForeground", true)
        set(activity, "chooserOpen", true)
        set(activity, "pickerPaused", false)

        val transfer = FileTransferHost(
            activity, Handler(Looper.getMainLooper()), requestSaveCode = 1, savedInstanceState = null,
            macName = { "Fixture Mac" }, isForeground = { true }, isLocked = { false }, tell = { null },
            updateVersion = { null }, onProgressChanged = {}, dialogPane = { null },
        )
        val receiver = get(transfer, "state") as FileReceiveSession
        val offer = FileTransfer.Offer(
            transferId, "note.txt", 5L,
            "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824", "text/plain",
        )
        receiver.onOffer(offer, paired = true, foreground = true, locked = false, nowMs = 1_000L)
        assertTrue(receiver.phase is FileReceiveSession.Phase.Offered)
        set(activity, "fileTransfer", transfer)

        val session = Session(
            Target("127.0.0.1", 1, ByteArray(32)), DeviceIdentity.generate(),
            "Fixture viewer", "0.6.2", "0", object : SessionListener {},
        )
        val discarded = mutableListOf<String>()
        val update = GalaxyUpdate(
            activity, Handler(Looper.getMainLooper()), current = { null }, ready = { false },
            tell = {}, discard = { discarded += it }, receiving = { false },
            dialogPane = { null }, onProgressChanged = {},
        )
        val requestClass = Class.forName("sill.android.GalaxyUpdate\$Request")
        val request = requestClass.declaredConstructors.single { it.parameterCount == 6 }.newInstance(
            session, updateId, java.lang.Long.valueOf(10_000L), null, java.lang.Boolean.FALSE, null,
        )
        set(update, "request", request)
        set(activity, "galaxyUpdate", update)

        try {
            invoke(activity, "onPause")

            assertTrue("sound-check dialog stays on a visible pause", soundCheck.isShowing)
            assertTrue("quit confirmation stays on a visible pause", quitConfirm.isShowing)
            assertEquals(7, get(activity, "quitForegroundEpoch"))
            assertTrue(get(activity, "signInForeground") as Boolean)
            assertTrue(get(activity, "audioForeground") as Boolean)
            assertFalse(get(activity, "pickerPaused") as Boolean)
            assertTrue(get(activity, "chooserOpen") as Boolean)
            assertTrue("offered file stays offered on a visible pause", receiver.phase is FileReceiveSession.Phase.Offered)
            assertTrue("update download is not discarded on a visible pause", discarded.isEmpty())
            assertSame(request, get(update, "request"))

            invoke(activity, "leaveForeground")

            assertFalse(soundCheck.isShowing)
            assertFalse(quitConfirm.isShowing)
            assertEquals(8, get(activity, "quitForegroundEpoch"))
            assertFalse(get(activity, "signInForeground") as Boolean)
            assertFalse(get(activity, "audioForeground") as Boolean)
            assertTrue(get(activity, "pickerPaused") as Boolean)
            assertFalse(get(activity, "chooserOpen") as Boolean)
            assertEquals("stop cancels the offered file", FileReceiveSession.Phase.Idle, receiver.phase)
            assertEquals(listOf(updateId), discarded)
            assertNull(get(update, "request"))
        } finally {
            session.close()
        }
    }

    private fun invoke(target: Any, name: String) {
        target.javaClass.getDeclaredMethod(name).apply { isAccessible = true }.invoke(target)
    }

    private fun set(target: Any, name: String, value: Any?) {
        target.javaClass.getDeclaredField(name).apply { isAccessible = true }.set(target, value)
    }

    private fun get(target: Any, name: String): Any? =
        target.javaClass.getDeclaredField(name).apply { isAccessible = true }.get(target)
}
