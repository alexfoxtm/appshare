package sill.android

import android.graphics.Bitmap
import android.graphics.Canvas
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.TextView
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.io.File
import sill.protocol.DesignTokens as D

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], manifest = Config.NONE, qualifiers = "ldltr-w411dp-h891dp-xhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class PairCodeRowTest {
    private val context get() = RuntimeEnvironment.getApplication()

    @Test fun pastedCodeKeepsSixDigits() {
        val field = EditText(context)
        field.filters = arrayOf(PairCodeRow.digitsFilter())
        field.setText("482 913-55")
        assertEquals("482913", field.text.toString())
    }

    @Test fun oneRowOfSixCellsInTwoGroupsOfThree() {
        val row = PairCodeRow(context)
        row.render("4829", focused = true)
        assertEquals(6, cells(row.row).size)
        assertEquals("4829", digits(row.row))
        assertEquals(listOf(4), caretCells(row.row))
        val line = row.row.getChildAt(0) as LinearLayout
        val fourth = line.getChildAt(3).layoutParams as LinearLayout.LayoutParams
        val second = line.getChildAt(1).layoutParams as LinearLayout.LayoutParams
        // The gap between the groups (before the fourth cell) is wider than the gap inside one.
        assertTrue(fourth.marginStart > second.marginStart)
    }

    @Test fun errorWordsShowOnceUnderTheRow() {
        val row = PairCodeRow(context)
        row.render("482913", CodePhase.Error("The code has 6 digits."))
        val shown = mutableListOf<TextView>()
        collect(row) { if (it is TextView && it.visibility == View.VISIBLE && it.text.startsWith("The code has")) shown += it }
        assertEquals(1, shown.size)
        row.render("48291", CodePhase.Entry)
        shown.clear()
        collect(row) { if (it is TextView && it.visibility == View.VISIBLE && it.text.startsWith("The code has")) shown += it }
        assertEquals(0, shown.size)
    }

    /** Writes the S2 picture: a partly typed code, the error state, and the Pair button. */
    @Test fun drawsTheRowToPng() {
        val sheet = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            val pad = GalaxyStyles.dp(context, D.Layout.GUTTER_DP)
            setPadding(pad, pad, pad, pad)
            background = android.graphics.drawable.ColorDrawable(D.Bg.SURFACE)
        }
        fun label(text: String) = TextView(context).apply {
            this.text = text
            setTextColor(D.Text.SECONDARY)
            GalaxyType.FOOTNOTE.style(this)
        }
        val typing = PairCodeRow(context).apply { render("4829", focused = true) }
        val failed = PairCodeRow(context).apply { render("48291", CodePhase.Error("The code has 6 digits.")) }
        val pair = Button(context).apply { text = "Pair" }
        GalaxyStyles.button(pair, ButtonHierarchy.PRIMARY, ButtonSize.LG, fullWidth = true)
        val wide = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
        fun gap(dp: Int) = LinearLayout.LayoutParams(wide).apply { topMargin = GalaxyStyles.dp(context, dp) }
        sheet.addView(label("Typing: 4 of 6 digits"), wide)
        sheet.addView(typing, gap(D.Space.SM_DP))
        sheet.addView(pair, gap(D.Space.MD_DP))
        sheet.addView(label("Too short"), gap(D.Space.XL_DP))
        sheet.addView(failed, gap(D.Space.SM_DP))
        val width = GalaxyStyles.dp(context, 411)
        sheet.measure(View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY), View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED))
        sheet.layout(0, 0, sheet.measuredWidth, sheet.measuredHeight)
        val bitmap = Bitmap.createBitmap(sheet.measuredWidth, sheet.measuredHeight, Bitmap.Config.ARGB_8888)
        sheet.draw(Canvas(bitmap))
        val out = File(System.getProperty("appshare.snapshotDir") ?: "build/snapshots", "pairing-row.png")
        out.parentFile?.mkdirs()
        out.outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
        assertNotNull(typing.row.parent)
        assertNull(caretCells(failed.row).firstOrNull())
    }

    private fun cells(row: CodeCellsView): List<TextView> {
        val line = row.getChildAt(0) as LinearLayout
        return List(line.childCount) { line.getChildAt(it) as TextView }
    }

    private fun digits(row: CodeCellsView) = cells(row).joinToString("") { it.text }

    private fun caretCells(row: CodeCellsView) = cells(row).withIndex().filter { it.value.foreground != null }.map { it.index }

    private fun collect(view: View, visit: (View) -> Unit) {
        visit(view)
        if (view is ViewGroup) for (i in 0 until view.childCount) collect(view.getChildAt(i), visit)
    }
}
