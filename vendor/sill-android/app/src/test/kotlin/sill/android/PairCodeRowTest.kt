package sill.android

import android.graphics.Bitmap
import android.graphics.Canvas
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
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

    /**
     * H5: both Add Mac dialogs' inner widths at 320, 360 and 416 dp, at normal and large type,
     * keep six whole digits, the 3 + 3 grouping, the last caret and the error words. The same
     * attached row is then re-measured wide → narrow → wide, as an open sheet shrinking does.
     */
    @Test fun sixCellsFitBothDialogPaddingsAtNarrowWidths() {
        for (scale in listOf(1f, 1.3f)) {
            RuntimeEnvironment.setFontScale(scale)
            try {
                for (width in listOf(320, 360, 416)) {
                    for (pad in listOf(D.Layout.GUTTER_DP, D.Layout.WINDOW_PADDING_DP)) {
                        val inner = width - 2 * D.Layout.GUTTER_DP - 2 * pad
                        val case = "$width dp with $pad dp padding at $scale"
                        val (frame, pair) = measuredRow(inner, "48291")
                        val cells = cells(pair.row)
                        val digit = "0123456789".maxOf { cells[0].paint.measureText(it.toString()) }
                        assertEquals(case, 6, cells.size)
                        assertEquals(case, 1, cells.map { it.width }.distinct().size)
                        assertEquals(case, listOf(5), caretCells(pair.row))
                        for ((index, cell) in cells.withIndex()) {
                            assertTrue("$case cell $index keeps its digit", cell.width >= digit + GalaxyStyles.dp(context, 4))
                            assertTrue("$case cell $index keeps its line", cell.height >= cell.paint.fontMetrics.run { bottom - top })
                            if (index > 0) assertTrue("$case cell $index does not overlap", cells[index - 1].right <= cell.left)
                            assertTrue("$case cell $index stays in the row", cell.right <= pair.row.measuredWidth)
                        }
                        assertTrue(case, cells[3].left - cells[2].right > cells[1].left - cells[0].right)
                        val bitmap = Bitmap.createBitmap(frame.measuredWidth, frame.measuredHeight, Bitmap.Config.ARGB_8888)
                        frame.draw(Canvas(bitmap))
                        val caret = cells[5].foreground
                        assertNotNull("$case caret in the last cell", caret)
                        assertTrue("$case caret stays in its cell", caret.bounds.right <= cells[5].width)
                        pair.render("48291", CodePhase.Error("The code has 6 digits."))
                        remeasure(frame)
                        val words = errorWords(pair.row)
                        assertNotNull("$case error words show once", words)
                        assertTrue("$case error words stay in the row", words!!.measuredWidth <= pair.row.measuredWidth)
                        pair.render("482913", CodePhase.Entry)
                        remeasure(frame)
                        assertNull("$case correction clears the words", errorWords(pair.row))
                        assertEquals(case, 6, digits(pair.row).length)
                    }
                }
            } finally {
                RuntimeEnvironment.setFontScale(1f)
            }
        }
        // The sheet can open wide and shrink while the row stays attached: one row, wide → narrow → wide.
        val (frame, pair) = measuredRow(416, "48291")
        for (width in listOf(416, 240, 416)) {
            measureAt(frame, width)
            val case = "attached row at $width dp"
            val cells = cells(pair.row)
            assertEquals(case, 6, cells.size)
            assertEquals(case, 1, cells.map { it.width }.distinct().size)
            assertEquals(case, listOf(5), caretCells(pair.row))
            for ((index, cell) in cells.withIndex()) {
                if (index > 0) assertTrue("$case cell $index does not overlap", cells[index - 1].right <= cell.left)
                assertTrue("$case cell $index stays in the row", cell.right <= pair.row.measuredWidth)
            }
            assertTrue(case, cells[3].left - cells[2].right > cells[1].left - cells[0].right)
        }
    }

    /** H5 failure path: when no cell can hold one digit, grouped text keeps all six uncropped and keeps the caret. */
    @Test fun groupedTextKeepsAllSixDigitsWhenCellsCannotFit() {
        val (frame, pair) = measuredRow(120, "482913")
        val grouped = groupedText(pair.row)
        assertNotNull(grouped)
        assertEquals(View.VISIBLE, grouped!!.visibility)
        assertEquals("482913", grouped.text.filter { it.isDigit() }.toString())
        assertTrue(grouped.measuredWidth <= frame.measuredWidth)
        assertEquals(View.GONE, (cells(pair.row)[0].parent as View).visibility)

        // Empty and focused: the grouped line still shows the caret where the first digit goes.
        pair.render("", CodePhase.Entry, focused = true)
        remeasure(frame)
        val bitmap = Bitmap.createBitmap(frame.measuredWidth, frame.measuredHeight, Bitmap.Config.ARGB_8888)
        frame.draw(Canvas(bitmap))
        val bar = grouped.caret
        assertNotNull("empty focused grouped line keeps its caret", bar)
        assertTrue("caret has a visible size", bar!!.bounds.width() > 0 && bar.bounds.height() > 0)
        assertTrue("caret stays in the grouped line", bar.bounds.left >= 0 && bar.bounds.right <= grouped.width)
        // No caret without focus, or once every digit is in.
        pair.render("", CodePhase.Entry, focused = false)
        remeasure(frame)
        assertNull(grouped.caret)
        pair.render("482913", CodePhase.Entry, focused = true)
        remeasure(frame)
        assertNull(grouped.caret)
    }

    /** One PairCodeRow at [widthDp] inside the dialog's width, as MainActivity stacks it. */
    private fun measuredRow(widthDp: Int, code: String): Pair<FrameLayout, PairCodeRow> {
        val pair = PairCodeRow(context)
        pair.render(code, CodePhase.Entry, focused = true)
        val frame = FrameLayout(context)
        frame.addView(pair, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        // An attached row resolves its layout direction once. Without this the test re-resolves
        // margins on every measure and hides stale-margin bugs.
        frame.layoutDirection = View.LAYOUT_DIRECTION_LTR
        val width = GalaxyStyles.dp(context, widthDp)
        frame.measure(
            View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED),
        )
        frame.layout(0, 0, frame.measuredWidth, frame.measuredHeight)
        return frame to pair
    }

    private fun remeasure(frame: FrameLayout) {
        frame.measure(
            View.MeasureSpec.makeMeasureSpec(frame.measuredWidth, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED),
        )
        frame.layout(0, 0, frame.measuredWidth, frame.measuredHeight)
    }

    /** Re-measures the same attached row at a new dialog width, as the open sheet shrinking does. */
    private fun measureAt(frame: FrameLayout, widthDp: Int) {
        frame.measure(
            View.MeasureSpec.makeMeasureSpec(GalaxyStyles.dp(context, widthDp), View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED),
        )
        frame.layout(0, 0, frame.measuredWidth, frame.measuredHeight)
    }

    private fun errorWords(row: CodeCellsView): TextView? {
        var found: TextView? = null
        collect(row) { if (it is TextView && it.visibility == View.VISIBLE && it.text.startsWith("The code has")) found = it }
        return found
    }

    private fun cells(row: CodeCellsView): List<TextView> {
        val line = row.getChildAt(0) as LinearLayout
        return List(line.childCount) { line.getChildAt(it) as TextView }
    }

    private fun groupedText(row: CodeCellsView): GroupedCodeText? {
        var found: GroupedCodeText? = null
        collect(row) { if (it is GroupedCodeText) found = it }
        return found
    }

    private fun digits(row: CodeCellsView) = cells(row).joinToString("") { it.text }

    private fun caretCells(row: CodeCellsView) = cells(row).withIndex().filter { it.value.foreground != null }.map { it.index }

    private fun collect(view: View, visit: (View) -> Unit) {
        visit(view)
        if (view is ViewGroup) for (i in 0 until view.childCount) collect(view.getChildAt(i), visit)
    }
}
