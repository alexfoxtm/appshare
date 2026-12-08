package sill.android

import android.app.Activity
import android.app.AlertDialog
import android.graphics.drawable.ColorDrawable
import android.os.Looper
import android.view.ViewGroup
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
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
}
