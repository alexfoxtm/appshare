package sill.android

import com.termux.terminal.TerminalBuffer
import kotlin.math.hypot

/**
 * In-place selection in Termux external cell coordinates. Row 0 is the top of the active screen
 * and negative rows are scrollback. [Range.ordered] is the inclusive rectangle passed to
 * TerminalBuffer.getSelectedText (join wrapped lines, keep hard breaks) and TerminalRenderer.render.
 *
 * The gesture shape follows Termux TerminalView (long-press, drag, handles) and Herdr
 * `terminal.select` (cell and word selection, anchor plus moving end, alternate-screen select-all
 * covers only that screen). AppShare uses its existing Termux buffer and renderer.
 */
internal object TerminalSelection {
    enum class Handle { START, END }

    data class Cell(val col: Int, val row: Int)

    /** [start] is the anchor and [end] is the moving end, even when the end is above or left of the anchor. */
    data class Range(val start: Cell, val end: Cell) {
        fun ordered(): Ordered {
            val forward = start.row < end.row || (start.row == end.row && start.col <= end.col)
            val first = if (forward) start else end
            val second = if (forward) end else start
            return Ordered(first.col, first.row, second.col, second.row)
        }
    }

    data class Ordered(val left: Int, val top: Int, val right: Int, val bottom: Int)

    data class Screen(
        val columns: Int,
        val screenRows: Int,
        val transcriptRows: Int,
        val alternate: Boolean,
        val epoch: Long,
    )

    /** [fingerprint] is the text last read from [range]. Copy must read that text again from the live buffer. */
    data class Selection(val range: Range, val screen: Screen, val fingerprint: String)

    fun cellForPoint(
        x: Float,
        y: Float,
        leftInset: Float,
        topInset: Float,
        cellWidth: Float,
        lineHeight: Float,
        topRow: Int,
        screen: Screen,
        clampToEdges: Boolean,
    ): Cell? {
        if (cellWidth <= 0f || lineHeight <= 0f || screen.columns < 1 || screen.screenRows < 1) return null
        if (!clampToEdges && (x < leftInset || y < topInset)) return null
        val col = ((x - leftInset) / cellWidth).toInt()
        val visible = ((y - topInset) / lineHeight).toInt()
        if (!clampToEdges && (col !in 0 until screen.columns || visible !in 0 until screen.screenRows)) return null
        val cell = Cell(
            col.coerceIn(0, screen.columns - 1),
            visible.coerceIn(0, screen.screenRows - 1) + topRow,
        )
        return cell.takeIf { retained(Range(it, it), screen) }
    }

    fun extendWord(word: Range, to: Cell, screen: Screen): Range {
        val cell = clamp(to, screen)
        return when {
            before(cell, word.start) -> Range(word.end, cell)
            before(word.end, cell) -> Range(word.start, cell)
            else -> word
        }
    }

    fun alignGlyphs(range: Range, screen: Screen, buffer: TerminalBuffer): Range {
        fun align(cell: Cell, first: Boolean): Cell {
            val adjacent = cell.col + if (first) -1 else 1
            if (adjacent !in 0 until screen.columns) return cell
            val line = buffer.allocateFullLineIfNecessary(buffer.externalToInternalRow(cell.row))
            return if (line.findStartOfColumn(cell.col) == line.findStartOfColumn(adjacent))
                cell.copy(col = adjacent) else cell
        }
        val forward = !before(range.end, range.start)
        return Range(align(range.start, forward), align(range.end, !forward))
    }

    fun selectAll(screen: Screen): Range {
        val top = if (screen.alternate) 0 else -screen.transcriptRows.coerceAtLeast(0)
        val lastCol = (screen.columns - 1).coerceAtLeast(0)
        val lastRow = (screen.screenRows - 1).coerceAtLeast(0)
        return Range(Cell(0, top), Cell(lastCol, lastRow))
    }

    fun editsStart(range: Range, handle: Handle): Boolean {
        val forward = range.start.row < range.end.row || (range.start.row == range.end.row && range.start.col <= range.end.col)
        return (handle == Handle.START) == forward
    }

    fun moveEndpoint(range: Range, editStart: Boolean, to: Cell, screen: Screen): Range {
        val next = clamp(to, screen)
        return if (editStart) range.copy(start = next) else range.copy(end = next)
    }

    fun followOutput(range: Range, rowsScrolled: Int, screen: Screen): Range? {
        if (screen.alternate) return if (rowsScrolled == 0 && retained(range, screen)) range else null
        val moved = if (rowsScrolled == 0) range else Range(
            range.start.copy(row = range.start.row - rowsScrolled),
            range.end.copy(row = range.end.row - rowsScrolled),
        )
        return moved.takeIf { retained(it, screen) }
    }

    fun retained(range: Range, screen: Screen): Boolean {
        if (screen.columns < 1 || screen.screenRows < 1) return false
        val ordered = range.ordered()
        val oldest = if (screen.alternate) 0 else -screen.transcriptRows.coerceAtLeast(0)
        return ordered.top >= oldest && ordered.bottom <= screen.screenRows - 1 &&
            ordered.left in 0 until screen.columns && ordered.right in 0 until screen.columns
    }

    /**
     * Keep a selection only when the shifted cells still hold the same text on the same grid.
     * Returns null when the copy would come from a resized, alternate, evicted, or rewritten screen.
     */
    fun reconcile(selection: Selection, rowsScrolled: Int, live: Screen, liveText: String): Selection? {
        if (live.columns != selection.screen.columns || live.screenRows != selection.screen.screenRows) return null
        if (live.alternate != selection.screen.alternate) return null
        val moved = followOutput(selection.range, rowsScrolled, live) ?: return null
        if (liveText != selection.fingerprint) return null
        return Selection(moved, live, selection.fingerprint)
    }

    fun copyIfCurrent(selection: Selection, live: Screen, liveText: String, requestCurrent: Boolean): String? {
        if (!requestCurrent) return null
        if (selection.screen.epoch != live.epoch) return null
        if (selection.screen.columns != live.columns || selection.screen.screenRows != live.screenRows) return null
        if (selection.screen.alternate != live.alternate) return null
        if (!retained(selection.range, live)) return null
        if (liveText != selection.fingerprint) return null
        return liveText
    }

    fun cellCenter(
        cell: Cell, leftInset: Float, topInset: Float, cellWidth: Float, lineHeight: Float, topRow: Int,
    ): Pair<Float, Float> =
        leftInset + (cell.col + 0.5f) * cellWidth to topInset + (cell.row - topRow + 0.5f) * lineHeight

    fun handlePoint(
        ordered: Ordered,
        handle: Handle,
        leftInset: Float,
        topInset: Float,
        cellWidth: Float,
        lineHeight: Float,
        topRow: Int,
    ): Pair<Float, Float> {
        val col = if (handle == Handle.START) ordered.left else ordered.right + 1
        val row = if (handle == Handle.START) ordered.top else ordered.bottom
        return leftInset + col * cellWidth to topInset + (row - topRow + 1) * lineHeight
    }

    fun handleAt(
        x: Float,
        y: Float,
        leftInset: Float,
        topInset: Float,
        cellWidth: Float,
        lineHeight: Float,
        topRow: Int,
        screenRows: Int,
        range: Range,
        slop: Float,
    ): Handle? {
        if (cellWidth <= 0f || lineHeight <= 0f || slop < 0f) return null
        val ordered = range.ordered()
        val start = handlePoint(ordered, Handle.START, leftInset, topInset, cellWidth, lineHeight, topRow)
        val end = handlePoint(ordered, Handle.END, leftInset, topInset, cellWidth, lineHeight, topRow)
        val startDistance = hypot(x - start.first, y - start.second)
        val endDistance = hypot(x - end.first, y - end.second)
        val visible = topRow until (topRow + screenRows)
        val nearStart = ordered.top in visible && startDistance <= slop
        val nearEnd = ordered.bottom in visible && endDistance <= slop
        return when {
            nearStart && (!nearEnd || startDistance <= endDistance) -> Handle.START
            nearEnd -> Handle.END
            else -> null
        }
    }

    private fun before(first: Cell, second: Cell) =
        first.row < second.row || (first.row == second.row && first.col < second.col)

    fun wordRange(origin: Cell, screen: Screen, cellText: (Int, Int) -> String): Range {
        if (blank(cellText(origin.col, origin.row))) return Range(origin, origin)
        var left = origin.col
        while (left > 0 && !blank(cellText(left - 1, origin.row))) left--
        var right = origin.col
        while (right + 1 < screen.columns && !blank(cellText(right + 1, origin.row))) right++
        return Range(Cell(left, origin.row), Cell(right, origin.row))
    }

    private fun clamp(cell: Cell, screen: Screen): Cell {
        if (screen.columns < 1 || screen.screenRows < 1) return cell
        val minRow = if (screen.alternate) 0 else -screen.transcriptRows.coerceAtLeast(0)
        return Cell(
            cell.col.coerceIn(0, screen.columns - 1),
            cell.row.coerceIn(minRow, screen.screenRows - 1),
        )
    }

    private fun blank(text: String) = text.isEmpty() || text.all { it.isWhitespace() }
}
