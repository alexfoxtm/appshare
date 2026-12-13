package sill.android

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.content.res.Resources
import android.os.Looper
import android.os.SystemClock
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.widget.SeekBar
import android.widget.TextView
import androidx.core.view.descendants
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import sill.protocol.ScopedSlider
import sill.protocol.WindowList
import java.time.Duration

/**
 * The native slider on the real App Windows StreamView: a tagged picture tap, the Mac's `open` for it (kind 219, as
 * MainActivity hands it over), a drag or a keyboard step that sends one `set`, and the Mac's `result`.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], manifest = Config.NONE, qualifiers = "w800dp-h1280dp-mdpi")
class ScopedSliderPanelTest {
    private val scope = "c3333333-3333-4333-8333-333333333333"
    private val nextScope = "d4444444-4444-4444-8444-444444444444"
    private val target = "b2222222-2222-4222-8222-222222222222"
    private val controller = Robolectric.buildActivity(Activity::class.java).create()
    private val activity = controller.get().apply { setTheme(android.R.style.Theme_Material_NoActionBar) }
    private val taps = mutableListOf<String>()
    private val sets = mutableListOf<ScopedSlider>()
    private var sendable = true
    private val stream = StreamView(Strings(activity), {}, {}, {}, {}, {}).apply {
        activity.setContentView(this)
        setVideoSize(1600, 1000)
        measure(View.MeasureSpec.makeMeasureSpec(800, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(1280, View.MeasureSpec.EXACTLY))
        layout(0, 0, 800, 1280)
        onWindowFeature(null)
        onHostList(list(scope), 1)
        onScopedFieldTap = { _, _, _, _, id -> taps += id; true }
        onScopedSlider = { _, _, message -> if (sendable) sets += message; sendable }
    }

    init {
        // As in MirrorFieldKeyboardTest: Robolectric shows an added window only when asked to.
        val marked = System.setProperty(MARK_WINDOWS_VISIBLE, "true")
        try {
            controller.start().resume().visible()
        } finally {
            if (marked == null) System.clearProperty(MARK_WINDOWS_VISIBLE) else System.setProperty(MARK_WINDOWS_VISIBLE, marked)
        }
        settle()
    }

    @Test fun aTappedSliderOpensAtTheMacsValueAndEachReleaseSendsOneSet() {
        tapPicture()
        present(open(taps.single(), """"value":5,"min":0,"max":100,"allowed":[0,5,20,100],"label":"Volume""""))
        val bar = bar()
        assertTrue(bar.isShown)
        assertEquals(listOf(3, 1, "Volume", "5"), listOf(bar.max, bar.progress, bar.contentDescription, bar.stateDescription))
        assertEquals("no write on open", emptyList<ScopedSlider>(), sets)

        drag(bar, to = 2)
        assertEquals(listOf(20.0), sets.map { it.value })
        assertEquals(target, sets.single().target)
        drag(bar, to = 3, cancel = true)
        assertEquals("cancelling the next drag restores the pending value", listOf(2, "20"), listOf(bar.progress, bar.stateDescription))
        assertEquals(listOf(20.0), sets.map { it.value })
        present(result(sets.last().edit!!, "set", 20.0))
        assertEquals(listOf(2, "20"), listOf(bar.progress, bar.stateDescription))

        // A keyboard (or TalkBack) step is its own release; the Mac snaps it and the control shows what the Mac holds.
        assertTrue(bar.onKeyDown(KeyEvent.KEYCODE_DPAD_LEFT, KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_DPAD_LEFT)))
        assertEquals(listOf(20.0, 5.0), sets.map { it.value })
        present(result(sets.last().edit!!, "set", 0.0))
        assertEquals(listOf(0, "0"), listOf(bar.progress, bar.stateDescription))

        // Back closes it without a write.
        assertTrue(stream.dismissScopedSlider())
        assertFalse(bar.isShown)
        assertEquals(2, sets.size)
        assertFalse(stream.dismissScopedSlider())

        // The screen and TalkBack read the Mac's tenth on a 0…100 slider, and the readback after a drag.
        tapPicture()
        present(open(taps.last(), """"value":25.4,"min":0,"max":100"""))
        assertEquals(listOf(254, "25.4"), listOf(bar.progress, bar.stateDescription))
        drag(bar, to = 700)
        present(result(sets.last().edit!!, "set", 70.2))
        assertEquals(listOf(702, "70.2"), listOf(bar.progress, bar.stateDescription))
    }

    @Test fun staleOpensTapsShareChangesAndRefusalsCloseItWithoutAWrite() {
        tapPicture()
        tapPicture()
        present(open(taps.first(), """"value":5,"min":0,"max":100"""))
        assertFalse("an open for an earlier tap", panelShown())

        present(open(taps.last(), """"value":5,"min":0,"max":100,"allowed":[0,5,20,100]"""))
        assertTrue(panelShown())
        drag(bar(), to = 1)
        assertEquals("the Mac's value is not sent", emptyList<ScopedSlider>(), sets)
        tapPicture()
        assertFalse("a picture tap closes it", panelShown())

        present(open(taps.last(), """"value":5,"min":0,"max":100"""))
        stream.onHostList(list(nextScope), 1)
        assertFalse("a replaced share closes it", panelShown())
        present(result("e0000001-0000-4000-8000-000000000001", "set", 40.0))
        assertFalse(panelShown())

        tapPicture()
        present(open(taps.last(), """"value":5,"min":0,"max":100""", nextScope))
        drag(bar(), to = 900, cancel = true)
        assertEquals("a cancelled touch sends nothing", emptyList<ScopedSlider>(), sets)
        assertEquals("and puts the thumb back", listOf(50, "5"), listOf(bar().progress, bar().stateDescription))
        drag(bar(), to = 900)
        val edit = sets.single().edit!!
        present(result(edit, "refused", null))
        assertFalse("a refusal closes it", panelShown())

        tapPicture()
        present(open(taps.last(), """"value":5,"min":0,"max":100""", nextScope))
        sendable = false
        drag(bar(), to = 100)
        assertFalse("an edit that cannot be sent closes it", panelShown())
        assertEquals(1, sets.size)
    }

    @Test fun theCardShowsACloseButtonNoteAndRangeCaptions() {
        tapPicture()
        present(open(taps.single(), """"value":5,"min":0,"max":100,"label":"Volume""""))
        val close = labeled("Close")
        val minimum = labeled("Minimum") as TextView
        val maximum = labeled("Maximum") as TextView
        val note = labeled("Slider note") as TextView
        assertTrue(close.isShown)
        assertEquals(listOf(44, 44), listOf(close.width, close.height))
        assertTrue(minimum.isShown && maximum.isShown)
        assertEquals(listOf("0", "100"), listOf(minimum.text.toString(), maximum.text.toString()))
        assertTrue(note.isShown)
        assertEquals(" ", note.text.toString())

        drag(bar(), to = 500)
        assertEquals("Setting on the Mac…", note.text.toString())
        val sent = sets.size
        assertTrue(close.performClick())
        settle()
        assertFalse(panelShown())
        assertEquals("close sends nothing", sent, sets.size)
    }

    private fun labeled(description: String) =
        stream.descendants.single { it.isShown && it.contentDescription == description }

    private fun list(selector: String) = WindowList.parse("""{
        "windows":[],"active":{"window":{"_0":8}},"scopedWindow":true,"launchID":"launch",
        "scopedFieldTap":1,"fieldTapScope":"$selector","scopedSlider":1
    }""".toByteArray())!!

    private fun open(tap: String, numbers: String, selector: String = scope) = ScopedSlider.parse(
        """{"op":"open","scope":"$selector","target":"$target","tap":"$tap",$numbers}""".toByteArray())!!

    private fun result(edit: String, status: String, value: Double?) = ScopedSlider.parse(
        ("""{"op":"result","scope":"${sets.lastOrNull()?.scope ?: scope}","target":"$target","edit":"$edit",""" +
            """"status":"$status"${value?.let { ",\"value\":$it" } ?: ""}}""").toByteArray())!!

    private fun present(message: ScopedSlider) {
        stream.presentScopedSlider(message)
        settle()
    }

    private fun bar() = stream.descendants.filterIsInstance<SeekBar>().single()

    private fun panelShown() = bar().isShown

    /** A finger presses the thumb's track, moves to position [to] and lets go (or the system cancels the touch). */
    private fun drag(bar: SeekBar, to: Int, cancel: Boolean = false) {
        val room = bar.width - bar.paddingLeft - bar.paddingRight
        val x = bar.paddingLeft + room * to.toFloat() / bar.max
        val y = bar.height / 2f
        val now = SystemClock.uptimeMillis()
        val last = if (cancel) MotionEvent.ACTION_CANCEL else MotionEvent.ACTION_UP
        for ((action, dx) in listOf(MotionEvent.ACTION_DOWN to x, MotionEvent.ACTION_MOVE to x + 0.4f, last to x)) {
            val event = MotionEvent.obtain(now, now, action, dx, y, 0)
            bar.dispatchTouchEvent(event)
            event.recycle()
        }
        settle()
    }

    /** A finger taps the middle of the shared window's picture. */
    private fun tapPicture() {
        val now = SystemClock.uptimeMillis()
        for (action in listOf(MotionEvent.ACTION_DOWN, MotionEvent.ACTION_UP)) {
            val event = MotionEvent.obtain(now, now, action, 400f, 640f, 0)
            stream.dispatchTouchEvent(event)
            event.recycle()
        }
        settle()
    }

    private fun settle() = shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(300))

    private companion object {
        const val MARK_WINDOWS_VISIBLE = "robolectric.areWindowsMarkedVisible"
    }

    /** The app's strings stand in as their ids: this module's tests run without the app's resource table. */
    private class Strings(base: Context) : ContextWrapper(base) {
        @Suppress("DEPRECATION")
        private val strings = object : Resources(base.resources.assets, base.resources.displayMetrics,
            base.resources.configuration) {
            override fun getText(id: Int): CharSequence =
                try { super.getText(id) } catch (_: NotFoundException) { "string #$id" }
        }

        override fun getResources(): Resources = strings
    }
}
