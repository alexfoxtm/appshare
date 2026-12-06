package sill.android

import android.app.Activity
import android.graphics.Rect
import android.os.Looper
import android.os.SystemClock
import android.view.MotionEvent
import android.view.View
import android.widget.HorizontalScrollView
import android.widget.TextView
import androidx.core.view.descendants
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import sill.protocol.Source
import sill.protocol.WindowInfo
import sill.protocol.WindowList
import java.util.concurrent.TimeUnit

/**
 * The windows-mode Dock in a real [StreamView]: hidden at first, its handle shows it, a tile per window of the shared
 * app and the picker tile last; a window tile switches as the header tab does and hides the Dock; a tap on the picture
 * outside it hides it and goes no further; opened with many windows, it shows the current one; a tap on a blank part
 * of the header or on the title hides it, and the header's control still acts in the same tap.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], manifest = Config.NONE, qualifiers = "w375dp-h720dp-mdpi")
class WindowDockTest {
    private val activity = Robolectric.buildActivity(Activity::class.java).setup().get().apply {
        setTheme(android.R.style.Theme_Material_NoActionBar)
    }
    private val list = WindowList("Fixture", listOf(
        WindowInfo(3, "Third", "Notes", "com.apple.Notes", 100, 100),
        WindowInfo(1, "First", "Notes", "com.apple.Notes", 100, 100),
        WindowInfo(2, "Second", "Notes", "com.apple.Notes", 100, 100),
    ), Source.Window(1), "fixture", null, null, null, null, scopedWindow = true,
        scopedWindowSwitch = "00000000-0000-4000-8000-000000000001")
    private val switches = mutableListOf<Long>()
    private var chosen = 0
    private val stream = StreamView(activity, {}, {}, {}, {}, {}).apply {
        activity.setContentView(this)
        windowPickerOffered = true
        onSwitchWindow = { _, id -> switches.add(id); true }
        onChooseWindow = { chosen++ }
        layOut()
        onWindowFeature(null)
        onHostList(list, 1)
        layOut()
    }

    private fun StreamView.layOut() {
        measure(View.MeasureSpec.makeMeasureSpec(375, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(720, View.MeasureSpec.EXACTLY))
        layout(0, 0, 375, 720)
    }

    private fun dock() = stream.descendants.filterIsInstance<DockBar>().single()
    private fun grip() = stream.descendants.filterIsInstance<DockGrip>().single()
    private fun tiles() = dock().descendants.filter { (it.tag as? String)?.let { tag -> tag.startsWith("window:") || tag == "otherApps" } == true }.toList()

    private fun reveal() {
        grip().performClick()
        stream.layOut()
    }

    @Test fun hiddenAtFirstThenTheWindowsInTabOrderAndThePickerLast() {
        assertEquals(View.GONE, dock().visibility)
        assertNotEquals(View.GONE, grip().visibility)
        reveal()
        assertEquals(View.VISIBLE, dock().visibility)
        assertEquals(listOf("window:1", "window:2", "window:3", "otherApps"), tiles().map { it.tag })
        assertEquals(listOf(true, false, false, false), tiles().map { it.isSelected })
        assertEquals(listOf(false, true, true, true), tiles().map { it.isEnabled })
        assertEquals(listOf("Notes, First", "Notes, Second", "Notes, Third", "Choose another app or window"),
            tiles().map { it.contentDescription.toString() })
        assertTrue("the Dock sits at the bottom of the picture", dock().bottom <= 720 && dock().top > 360)
    }

    @Test fun aWindowTileSwitchesAsTheHeaderTabDoesAndHidesTheDock() {
        reveal()
        tiles()[2].performClick()
        assertEquals(listOf(3L), switches)
        assertEquals(View.GONE, dock().visibility)
    }

    @Test fun theLastTileOpensThePicker() {
        reveal()
        tiles().last().performClick()
        assertEquals(1, chosen)
        assertEquals(View.GONE, dock().visibility)
    }

    @Test fun aTapOnThePictureOutsideTheDockHidesItAndGoesNoFurther() {
        reveal()
        val now = SystemClock.uptimeMillis()
        val down = MotionEvent.obtain(now, now, MotionEvent.ACTION_DOWN, 180f, 300f, 0)
        assertTrue(stream.dispatchTouchEvent(down))
        assertEquals(View.GONE, dock().visibility)
        val up = MotionEvent.obtain(now, now + 50, MotionEvent.ACTION_UP, 180f, 300f, 0)
        assertTrue(stream.dispatchTouchEvent(up))
        down.recycle()
        up.recycle()
        assertTrue(switches.isEmpty())
    }

    @Test fun openingTheDockWithManyWindowsShowsTheCurrentTile() {
        val many = list.copy(windows = (1L..16L).map { WindowInfo(it, "Window $it", "Notes", "com.apple.Notes", 100, 100) },
            active = Source.Window(16))
        stream.onHostList(many, 1)
        stream.layOut()
        shadowOf(Looper.getMainLooper()).idleFor(200, TimeUnit.MILLISECONDS)
        reveal()
        shadowOf(Looper.getMainLooper()).idleFor(200, TimeUnit.MILLISECONDS)
        val scroll = dock().descendants.filterIsInstance<HorizontalScrollView>().single()
        val row = scroll.getChildAt(0)
        val tile = dock().descendants.single { it.tag == "window:16" }
        assertTrue("the tiles do not fit, so the Dock scrolls", row.width > scroll.width && scroll.width > 0)
        val left = row.left + tile.left
        assertTrue("window 16 at ${left}..${left + tile.width} is in view at ${scroll.scrollX}..${scroll.scrollX + scroll.width}",
            left >= scroll.scrollX && left + tile.width <= scroll.scrollX + scroll.width)
    }

    /** A finger down and up at a point of the view, dispatched from its top as the system does. */
    private fun tapAt(x: Float, y: Float) {
        val now = SystemClock.uptimeMillis()
        val down = MotionEvent.obtain(now, now, MotionEvent.ACTION_DOWN, x, y, 0)
        val up = MotionEvent.obtain(now, now + 40, MotionEvent.ACTION_UP, x, y, 0)
        stream.dispatchTouchEvent(down)
        stream.dispatchTouchEvent(up)
        down.recycle()
        up.recycle()
        shadowOf(Looper.getMainLooper()).idleFor(50, TimeUnit.MILLISECONDS)
        stream.layOut()
    }

    private fun boxOf(target: View): Rect {
        val box = Rect()
        target.getDrawingRect(box)
        stream.offsetDescendantRectToMyCoords(target, box)
        return box
    }

    @Test fun aTapOnABlankPartOfTheHeaderOrOnTheTitleHidesTheDockAndTheHeaderStillActs() {
        // The header's title: the shared app's name, over the shown window's title.
        val title = stream.descendants.filterIsInstance<TextView>().single { it.isShown && it.text.toString() == "Notes" }
        val header = (title.parent as View).parent as View
        val bar = boxOf(header)
        assertTrue("the header is above the Dock's picture", bar.bottom <= 360)
        reveal()
        tapAt(bar.left + 3f, bar.exactCenterY())
        assertEquals("a tap on a blank part of the header hides the Dock", View.GONE, dock().visibility)
        assertTrue("and does nothing else", switches.isEmpty() && chosen == 0)
        reveal()
        val text = boxOf(title)
        tapAt(text.exactCenterX(), text.exactCenterY())
        assertEquals("a tap on the title hides the Dock", View.GONE, dock().visibility)
        assertEquals("and the title still opens the picker in the same tap", 1, chosen)
        assertTrue(switches.isEmpty())
    }

    @Test fun theShownWindowClosingTakesTheDockAway() {
        reveal()
        stream.onHostList(list.copy(windows = list.windows.filter { it.id != 1L }), 1)
        stream.layOut()
        assertEquals(View.GONE, dock().visibility)
        assertEquals(View.GONE, grip().visibility)
    }
}
