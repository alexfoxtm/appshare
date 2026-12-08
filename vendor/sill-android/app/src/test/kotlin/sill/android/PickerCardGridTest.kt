package sill.android

import android.app.Activity
import android.graphics.drawable.GradientDrawable
import android.util.TypedValue
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.TextView
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import sill.protocol.DesignTokens
import sill.protocol.WindowPicker
import kotlin.math.roundToInt

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], manifest = Config.NONE)
class PickerCardGridTest {
    private val activity = Robolectric.buildActivity(Activity::class.java).setup().get()

    @Test fun sheetHeaderShowsCancelAndRefreshAtLeast44() {
        val grid = PickerCardGrid(activity)
        val min = dp(PickerCardBoard.Chrome.ACTION_MIN_DP)
        assertEquals(View.VISIBLE, button(grid, PickerCardBoard.CANCEL).visibility)
        assertTrue(button(grid, PickerCardBoard.CANCEL).layoutParams.height >= min)
        assertTrue(button(grid, PickerCardBoard.REFRESH).layoutParams.height >= min)
        val windows = button(grid, PickerCardBoard.WINDOWS)
        assertEquals(dp(PickerCardBoard.Chrome.SEGMENT_MIN_HEIGHT_DP), windows.layoutParams.height)
        assertEquals(sp(PickerCardBoard.Chrome.TITLE_SP), windows.textSize, 0.5f)
        val track = windows.parent as View
        assertEquals(
            DesignTokens.withAlpha(PickerCardBoard.Chrome.TRACK_RGB, PickerCardBoard.Chrome.TRACK_ALPHA),
            (track.background as GradientDrawable).color?.defaultColor,
        )
        assertEquals(
            DesignTokens.withAlpha(PickerCardBoard.Chrome.SELECTED_RGB, PickerCardBoard.Chrome.SELECTED_ALPHA),
            (windows.background as GradientDrawable).color?.defaultColor,
        )
        grid.setInline(true)
        assertEquals(View.GONE, button(grid, PickerCardBoard.CANCEL).visibility)
        assertEquals(View.VISIBLE, button(grid, PickerCardBoard.REFRESH).visibility)
    }

    @Test fun emptyWindowsUseTheScreenRecordingSentenceAndARefreshButton() {
        val grid = PickerCardGrid(activity)
        grid.render(input(installed = false), emptyMap(), {}, {}, {})
        val shown = visibleText(grid)
        assertTrue(shown.contains(PickerCardBoard.EMPTY_TITLE))
        assertTrue(shown.contains(PickerCardBoard.EMPTY_DETAIL))
        assertEquals(2, shown.count { it == PickerCardBoard.REFRESH })
        assertTrue(shown.contains(PickerCardBoard.CANCEL))
    }

    @Test fun emptyAppsUseTheIphoneSentences() {
        val grid = PickerCardGrid(activity)
        grid.render(input(installed = true), emptyMap(), {}, {}, {})
        val shown = visibleText(grid)
        assertTrue(shown.contains(PickerCardBoard.EMPTY_OPEN_NOW))
        assertTrue(shown.contains(PickerCardBoard.EMPTY_APPS))
        assertTrue(shown.contains(PickerCardBoard.REFRESH))
    }

    private fun input(installed: Boolean) = PickerCardBoard.Input(
        WindowPicker.Phase.READY, emptyList(), "", installed, false, null, "offer", null,
    )

    private fun button(root: View, label: String): Button =
        buttons(root).first { it.text == label }

    private fun buttons(root: View): List<Button> {
        val out = ArrayList<Button>()
        fun walk(view: View) {
            if (view is Button) out += view
            if (view is ViewGroup) {
                for (index in 0 until view.childCount) walk(view.getChildAt(index))
            }
        }
        walk(root)
        return out
    }

    private fun visibleText(root: View): List<String> {
        val out = ArrayList<String>()
        fun walk(view: View) {
            if (view.visibility != View.VISIBLE) return
            if (view is TextView) out += view.text.toString()
            if (view is ViewGroup) {
                for (index in 0 until view.childCount) walk(view.getChildAt(index))
            }
        }
        walk(root)
        return out
    }

    private fun dp(value: Int) = (value * activity.resources.displayMetrics.density).roundToInt().coerceAtLeast(1)

    private fun sp(value: Int) = TypedValue.applyDimension(
        TypedValue.COMPLEX_UNIT_SP, value.toFloat(), activity.resources.displayMetrics,
    )
}
