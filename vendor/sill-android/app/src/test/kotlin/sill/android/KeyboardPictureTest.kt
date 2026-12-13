package sill.android

import android.app.Activity
import android.app.Application
import android.graphics.Insets
import android.os.Looper
import android.view.View
import android.view.WindowInsets
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import sill.protocol.ScopedFit
import sill.protocol.WindowList

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class, qualifiers = "w900dp-h600dp-mdpi")
class KeyboardPictureTest {
    @Test
    fun ordinaryWindowReportsTheLiveSlotOnlyWhenOptedIn() {
        Robolectric.buildActivity(Activity::class.java).setup().use { controller ->
            val activity = controller.get()
            val view = stream(activity)
            activity.setContentView(view)
            shadowOf(Looper.getMainLooper()).idle()
            view.onHostList(windowList("""{"window":{"_0":7}}"""), 1)
            view.layoutForKeyboard(0)
            val closed = checkNotNull(view.fitPicture())
            assertFalse(view.fitWindowAboveKeyboard)

            view.layoutForKeyboard(240)
            assertEquals(closed, view.fitPicture())

            val viewports = mutableListOf<ScopedFit.Picture>()
            view.onViewportChanged = { view.fitPicture()?.let(viewports::add) }
            view.fitWindowAboveKeyboard = true
            view.layoutForKeyboard(240)
            val open = checkNotNull(view.fitPicture()) {
                "No live viewport after layout (layout pending: ${view.isLayoutRequested}, height: ${view.height})"
            }
            assertEquals(closed.widthDp, open.widthDp, 0.0)
            assertTrue(open.heightDp in 1.0..(closed.heightDp - 180.0))
            assertEquals(listOf(open), viewports)
            view.layoutForKeyboard(240)
            assertEquals(listOf(open), viewports)
            assertTrue(stream(activity).fitWindowAboveKeyboard)

            view.layoutForKeyboard(0)
            assertEquals(closed, view.fitPicture())
            assertEquals(listOf(open, closed), viewports)
        }
    }

    @Test
    fun desktopKeepsItsClosedViewportWhenOptedIn() {
        Robolectric.buildActivity(Activity::class.java).setup().use { controller ->
            val view = stream(controller.get())
            controller.get().setContentView(view)
            view.onHostList(windowList("""{"desktop":{}}"""), 1)
            view.fitWindowAboveKeyboard = true
            view.layoutForKeyboard(0)
            val closed = checkNotNull(view.fitPicture())

            view.layoutForKeyboard(240)
            assertEquals(closed, view.fitPicture())
        }
    }

    @Test
    fun sharedWindowKeepsItsAspectFitAboveTheKeyboardAndRestoresTheFullFit() {
        val slot = PictureBox(0f, 80f, 1080f, 480f)
        val closed = PictureBox(160f, 0f, 920f, 1000f)
        val caret = 0.92f
        val scale = KeyboardPicture.scale(mirror = false, mirrorScale = PictureScale.DEFAULT, sharedWindow = true)
        val open = KeyboardPicture.open(slot, 1920, 1080, caret, scale, zoom = 1f)
        val fit = PictureFill.fitted(slot, 1920, 1080)
        assertEquals(fit.left, open.left, 0.001f)
        assertEquals(fit.top, open.top, 0.001f)
        assertEquals(fit.right, open.right, 0.001f)
        assertEquals(fit.bottom, open.bottom, 0.001f)
        assertEquals(1080f / 1920f, open.height / open.width, 0.001f)
        assertTrue("the whole window is inside the keyboard slot",
            open.left >= slot.left && open.right <= slot.right && open.top >= slot.top && open.bottom <= slot.bottom)
        assertTrue("aspect fit, not the full slot width", open.width < slot.width)
        assertEquals(open, KeyboardPicture.visible(open, slot))
        assertTrue(KeyboardPicture.hits(open, slot, slot.centerX, open.centerY))

        // Magnified, the caret still picks where the window sits in the shorter slot.
        val zoomed = KeyboardPicture.open(slot, 1920, 1080, caret, scale, zoom = 2f)
        assertTrue(zoomed.height > slot.height)
        val caretY = zoomed.top + caret * zoomed.height
        assertTrue(caretY >= slot.top && caretY <= slot.bottom)

        assertEquals(closed, KeyboardPicture.frame(slot, 1920, 1080, false, caret, closed))
    }

    @Test
    fun fullWindowFillsTheWidthAboveTheKeyboardAndRestoresTheFullFit() {
        // The whole-host Desktop keeps the full slot width: the production selection has no scale for it.
        showAndHide(PictureBox(0f, 24f, 800f, 280f), PictureBox(40f, 0f, 760f, 900f), 0.2f,
            KeyboardPicture.scale(mirror = false, mirrorScale = PictureScale.DEFAULT, sharedWindow = false))
    }

    @Test
    fun mirrorToggleChangesScaleAndPinchGrowsTheFitAboveTheKeyboard() {
        val slot = PictureBox(0f, 100f, 1000f, 500f)
        val fill = PictureScale.FILL
        val fit = fill.toggled()
        val filled = KeyboardPicture.open(slot, 1600, 800, 0.9f, fill, zoom = 1f)
        val fitted = KeyboardPicture.open(slot, 1600, 800, 0.9f, fit, zoom = 1f)
        val zoomed = KeyboardPicture.open(slot, 1600, 800, 0.9f, fit, zoom = 2f)

        assertEquals(PictureBox(0f, 0f, 1000f, 500f), filled)
        assertEquals(PictureBox(100f, 100f, 900f, 500f), fitted)
        assertEquals(2f * fitted.width, zoomed.width, 0.001f)
        assertEquals(2f * fitted.height, zoomed.height, 0.001f)
        assertTrue(KeyboardPicture.hits(zoomed, slot, slot.centerX, zoomed.top + 0.9f * zoomed.height))
    }

    private fun stream(activity: Activity) = StreamView(
        activity, send = {}, onWindows = {}, onDisconnect = {}, onMenus = {}, onPaste = {},
    )

    private fun windowList(active: String) = checkNotNull(WindowList.parse(
        """{"active":$active,"windows":[{"id":7,"title":"Note","appName":"Fixture","bundleID":"fixture","width":900,"height":600}]}"""
            .encodeToByteArray(),
    ))

    private fun StreamView.layoutForKeyboard(imeBottom: Int) {
        val ime = WindowInsets.Type.ime()
        dispatchApplyWindowInsets(WindowInsets.Builder()
            .setInsets(ime, Insets.of(0, 0, 0, imeBottom))
            .setVisible(ime, imeBottom > 0)
            .build())
        measure(View.MeasureSpec.makeMeasureSpec(900, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(600, View.MeasureSpec.EXACTLY))
        layout(0, 0, 900, 600)
        shadowOf(Looper.getMainLooper()).idle()
    }

    private fun showAndHide(slot: PictureBox, closed: PictureBox, caret: Float, scale: PictureScale? = null) {
        val open = KeyboardPicture.open(slot, 1920, 1080, caret, scale, zoom = 1f)
        assertEquals(slot.left, open.left)
        assertEquals(slot.right, open.right)
        assertEquals(1080f / 1920f, open.height / open.width, 0.001f)
        assertTrue(open.width > closed.width * 0.5f)
        val caretY = open.top + caret * open.height
        assertTrue(caretY >= slot.top && caretY <= slot.bottom)
        val seen = KeyboardPicture.visible(open, slot)
        assertEquals(slot.left, seen.left)
        assertEquals(slot.right, seen.right)
        assertTrue(KeyboardPicture.hits(open, slot, slot.centerX, caretY.coerceIn(slot.top, slot.bottom - 1f)))
        assertFalse(KeyboardPicture.hits(open, slot, slot.left - 4f, slot.centerY))
        assertFalse(KeyboardPicture.hits(open, slot, slot.centerX, open.top - 2f))
        assertEquals(closed, KeyboardPicture.frame(slot, 1920, 1080, false, caret, closed))
    }
}
