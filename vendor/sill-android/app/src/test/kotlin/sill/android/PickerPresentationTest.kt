package sill.android

import android.app.Activity
import android.app.AlertDialog
import android.graphics.drawable.ColorDrawable
import android.os.Looper
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ImageButton
import android.widget.RadioButton
import androidx.core.view.descendants
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowAlertDialog
import sill.protocol.DesignTokens
import sill.protocol.PickerPreviews
import sill.protocol.WindowPicker

/** iPhone picker presentation: inline in the stream, otherwise a full-screen sheet over black. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], qualifiers = "w400dp-h800dp-mdpi")
class PickerPresentationTest {
    @Test
    fun inlineOfferIsNotAnAlertDialogAndOtherOfferIsFullScreenSheet() {
        val activity = Robolectric.buildActivity(Activity::class.java).setup().get()
        val host = FrameLayout(activity)
        activity.setContentView(host)
        val rows = listOf(
            WindowPicker.Choice("a", "Example", "Doc A", kind = WindowPicker.WINDOW_KIND),
            WindowPicker.Choice("b", "Notes", "Doc B", kind = WindowPicker.WINDOW_KIND),
        )

        val inline = WindowChoiceDialog(activity) { null }
        inline.showInline(
            host, WindowPicker.Phase.READY, rows, 0, 1, null, "offer-inline", null,
            { _, _ -> }, {}, { _, _ -> },
            supportsSearch = true,
        )
        shadowOf(Looper.getMainLooper()).idle()
        assertNull(ShadowAlertDialog.getLatestAlertDialog())
        assertTrue(host.childCount > 0)
        assertFalse(host.descendants.any { it.tag == PICKER_FULL_SCREEN_SHEET })
        assertTrue(host.descendants.filterIsInstance<EditText>().any { it.contentDescription == "Search apps and windows" })
        assertTrue(host.descendants.filterIsInstance<Button>().any { it.text.startsWith("All") })
        assertTrue(host.descendants.filterIsInstance<PickerCardGrid>().any())

        val sheet = WindowChoiceDialog(activity) { null }
        sheet.show(
            WindowPicker.Phase.READY, rows, 0, 1, null, "offer-sheet", null,
            { _, _ -> }, {}, { _, _ -> }, {},
            supportsSearch = true,
        )
        shadowOf(Looper.getMainLooper()).idle()
        val dialog = ShadowAlertDialog.getLatestAlertDialog()
        assertNotNull(dialog)
        assertTrue(dialog.isShowing)
        assertEquals(PICKER_FULL_SCREEN_SHEET, dialog.window!!.decorView.tag)
        val params = dialog.window!!.attributes
        assertEquals(ViewGroup.LayoutParams.MATCH_PARENT, params.width)
        assertEquals(ViewGroup.LayoutParams.MATCH_PARENT, params.height)
        val background = dialog.window!!.decorView.background
        assertTrue(background is ColorDrawable)
        assertEquals(DesignTokens.Neutral.CANVAS, (background as ColorDrawable).color)
        val cancel = dialog.getButton(AlertDialog.BUTTON_NEGATIVE)
        assertEquals("Cancel", cancel.text.toString())
        assertEquals("Cancel", cancel.contentDescription)
        val root = dialog.window!!.decorView as ViewGroup
        assertTrue(root.descendants.filterIsInstance<EditText>().any { it.contentDescription == "Search apps and windows" })
        assertTrue(root.descendants.filterIsInstance<Button>().any { it.text.startsWith("All") })
        assertTrue(root.descendants.filterIsInstance<PickerCardGrid>().any())
        assertFalse(host.descendants.any { it === root })
    }

    @Test
    fun openSheetMovesToTheNewFoldBoundsBothWays() {
        val activity = Robolectric.buildActivity(Activity::class.java).setup().get()
        var pane: android.graphics.Rect? = null
        val picker = WindowChoiceDialog(activity) { pane }
        val rows = listOf(WindowPicker.Choice("a", "Example", "Doc A", kind = WindowPicker.WINDOW_KIND))
        picker.show(
            WindowPicker.Phase.READY, rows, 0, 1, null, "offer-fold", null,
            { _, _ -> }, {}, { _, _ -> }, {},
        )
        shadowOf(Looper.getMainLooper()).idle()
        val dialog = ShadowAlertDialog.getLatestAlertDialog()
        val window = dialog.window!!
        assertEquals(PICKER_FULL_SCREEN_SHEET, window.decorView.tag)
        val fold = {
            activity.window.decorView.viewTreeObserver.dispatchOnGlobalLayout()
            shadowOf(Looper.getMainLooper()).idle()
        }

        // Unfold into a book posture: the open sheet leaves full screen for the 200 px pane.
        pane = android.graphics.Rect(0, 0, 200, 800)
        fold()
        assertTrue(dialog.isShowing)
        assertNull(window.decorView.tag)
        assertTrue(window.attributes.width in 1..200)
        assertEquals(0.44f, window.attributes.dimAmount, 0.001f)
        assertFalse(window.decorView.background is ColorDrawable)

        // Fold back: the same open dialog returns to the edge-to-edge sheet over black.
        pane = null
        fold()
        assertTrue(dialog.isShowing)
        assertEquals(PICKER_FULL_SCREEN_SHEET, window.decorView.tag)
        assertEquals(ViewGroup.LayoutParams.MATCH_PARENT, window.attributes.width)
        assertEquals(ViewGroup.LayoutParams.MATCH_PARENT, window.attributes.height)
        assertEquals(0f, window.attributes.dimAmount, 0.001f)
        assertEquals(DesignTokens.Neutral.CANVAS, (window.decorView.background as ColorDrawable).color)
        assertEquals(dialog, ShadowAlertDialog.getLatestAlertDialog())
    }

    @Test
    fun compactWidthKeepsTheCardGrid() {
        val root = measuredPicker(400, 800)
        assertTrue(root.descendants.filterIsInstance<PickerCardGrid>().any())
        assertTrue(root.descendants.filterIsInstance<Button>().any { it.text == "Apps" })
        assertTrue(root.descendants.filterIsInstance<Button>().any { it.text == "Windows" })
        assertTrue(root.descendants.filterIsInstance<RadioButton>().any { it.text == "Running" })
        assertTrue(root.descendants.filterIsInstance<RadioButton>().any { it.text == "All Apps" })
        assertTrue(root.descendants.filterIsInstance<Button>().any { it.text.toString().startsWith("All ") })
        assertTrue(root.descendants.filterIsInstance<ImageButton>().any { it.contentDescription?.contains("favorites") == true })
        assertFalse(root.descendants.filterIsInstance<android.widget.TextView>().any { it.text == "Choose an app" })
    }

    @Test
    @Config(qualifiers = "w850dp-h800dp-mdpi")
    fun expandedWidthMountsTheCardGridInsteadOfTheLegacyPanes() {
        val root = measuredPicker(850, 800)
        assertTrue(root.descendants.filterIsInstance<PickerCardGrid>().any())
        assertTrue(root.descendants.filterIsInstance<Button>().any { it.text == "Apps" })
        assertTrue(root.descendants.filterIsInstance<Button>().any { it.text == "Windows" })
        assertFalse(root.descendants.filterIsInstance<android.widget.TextView>().any { it.text == "Choose an app" })
        assertFalse(root.descendants.any { it.tag == "apps" || it.tag == "windows" })
        assertFalse(root.descendants.filterIsInstance<ImageButton>().any { it.contentDescription?.contains("favorites") == true })
        assertFalse(root.descendants.filterIsInstance<RadioButton>().any { it.text == "Running" || it.text == "All Apps" })
        assertFalse(root.descendants.filterIsInstance<Button>().any {
            val token = it.tag as? String
            if (token == "catalog:running" || token == "catalog:all") return@any false
            val label = it.text?.toString().orEmpty()
            label.startsWith("All ") || it.contentDescription?.startsWith("Filter by") == true ||
                it.contentDescription?.startsWith("All apps") == true
        })
        assertFalse(root.descendants.filterIsInstance<PickerPreviewRail>().any())
        assertFalse(root.descendants.filterIsInstance<android.widget.TextView>().any { it.text == "Window Previews" })
    }

    @Test
    fun readyListAsksForTheNextWindowPage() {
        val activity = Robolectric.buildActivity(Activity::class.java).setup().get()
        val picker = WindowChoiceDialog(activity) { null }
        val rows = listOf(WindowPicker.Choice("a", "Claude", "Chat", kind = WindowPicker.WINDOW_KIND))
        val asked = ArrayList<Int>()
        picker.show(
            WindowPicker.Phase.READY, rows, 0, 2, null, "offer-pages", null,
            { _, _ -> }, {}, { page, offer ->
                assertEquals("offer-pages", offer)
                asked += page
            }, {},
        )
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(listOf(1), asked)
        picker.show(
            WindowPicker.Phase.READY, rows, 0, 2, 1, "offer-pages", null,
            { _, _ -> }, {}, { page, _ -> asked += page }, {},
        )
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(listOf(1), asked)
        picker.show(
            WindowPicker.Phase.READY, rows, 1, 2, null, "offer-pages", null,
            { _, _ -> }, {}, { page, _ -> asked += page }, {},
        )
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(listOf(1), asked)
    }

    private fun measuredPicker(widthPx: Int, heightPx: Int): ViewGroup {
        val activity = Robolectric.buildActivity(Activity::class.java).setup().get()
        val picker = WindowChoiceDialog(activity) { null }
        val rows = listOf(
            WindowPicker.Choice(
                "a", "Example", "Doc A", kind = WindowPicker.WINDOW_KIND, bundleID = "com.example",
            ),
            WindowPicker.Choice(
                "b", "Notes", "Doc B", kind = WindowPicker.WINDOW_KIND, bundleID = "com.notes",
            ),
        )
        picker.setFavorites(setOf("com.example"), true) { _, _ -> }
        picker.show(
            WindowPicker.Phase.READY, rows, 0, 1, null, "offer-width", null,
            { _, _ -> }, {}, { _, _ -> }, {},
            supportsAllApps = true,
            supportsSearch = true,
            previewCards = emptyMap<String, PickerPreviews.Card>(),
            previewAvailable = true,
        )
        shadowOf(Looper.getMainLooper()).idle()
        val dialog = ShadowAlertDialog.getLatestAlertDialog()
        val root = dialog.window!!.decorView as ViewGroup
        repeat(5) {
            root.measure(
                View.MeasureSpec.makeMeasureSpec(widthPx, View.MeasureSpec.EXACTLY),
                View.MeasureSpec.makeMeasureSpec(heightPx, View.MeasureSpec.EXACTLY),
            )
            root.layout(0, 0, widthPx, heightPx)
            shadowOf(Looper.getMainLooper()).idle()
        }
        return root
    }
}
