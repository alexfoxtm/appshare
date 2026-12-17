package sill.android

import com.termux.terminal.TerminalBuffer
import com.termux.terminal.TerminalEmulator
import com.termux.terminal.TerminalOutput
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TerminalSelectionTest {
    @Test fun twoLineScrollbackSelectionCopiesThoseCells() {
        val buffer = TerminalBuffer(8, 6, 3)
        write(buffer, 0, "abcd")
        write(buffer, 1, "ef gh")
        write(buffer, 2, "ijkl")
        val screen = TerminalSelection.Screen(8, 3, buffer.activeTranscriptRows, alternate = false, epoch = 1)
        val word = TerminalSelection.wordRange(TerminalSelection.Cell(3, 1), screen) { col, row ->
            buffer.getSelectedText(col, row, col, row, true, false)
        }
        assertEquals(TerminalSelection.Cell(3, 1), word.start)
        assertEquals(TerminalSelection.Cell(4, 1), word.end)
        val span = TerminalSelection.Range(TerminalSelection.Cell(1, 0), TerminalSelection.Cell(1, 1))
        val before = buffer.getSelectedText(1, 0, 1, 1, true, false)
        assertEquals("bcd\nef", before)
        buffer.scrollDownOneLine(0, 3, 0)
        val live = screen.copy(transcriptRows = buffer.activeTranscriptRows, epoch = 2)
        val moved = TerminalSelection.followOutput(span, 1, live)
        val after = buffer.getSelectedText(moved!!.ordered().left, moved.ordered().top, moved.ordered().right, moved.ordered().bottom, true, false)
        assertEquals("bcd\nef", after)
        assertEquals(-1, moved.ordered().top)
        assertEquals(0, moved.ordered().bottom)
        val kept = TerminalSelection.reconcile(
            TerminalSelection.Selection(span, screen, before), 1, live, after,
        )
        assertEquals("bcd\nef", TerminalSelection.copyIfCurrent(kept!!, live, after, requestCurrent = true))

        val whole = TerminalSelection.selectAll(live)
        assertEquals(-live.transcriptRows, whole.ordered().top)
        assertEquals(live.screenRows - 1, whole.ordered().bottom)
        val alternate = TerminalSelection.selectAll(live.copy(alternate = true, transcriptRows = 4))
        assertEquals(0, alternate.ordered().top)
        assertEquals(live.screenRows - 1, alternate.ordered().bottom)

        val stored = span
        val upper = TerminalSelection.cellForPoint(28f, 18f, leftInset = 8f, topInset = 11f, cellWidth = 10f, lineHeight = 20f, topRow = -1, screen = live, clampToEdges = false)
        val lower = TerminalSelection.cellForPoint(28f, 18f, leftInset = 8f, topInset = 11f, cellWidth = 10f, lineHeight = 20f, topRow = 0, screen = live, clampToEdges = false)
        assertEquals(-1, upper!!.row)
        assertEquals(0, lower!!.row)
        assertEquals(stored, span)
        val handle = TerminalSelection.handlePoint(moved.ordered(), TerminalSelection.Handle.END, 8f, 11f, 10f, 20f, topRow = -1)
        assertEquals(
            TerminalSelection.Handle.END,
            TerminalSelection.handleAt(handle.first, handle.second, 8f, 11f, 10f, 20f, topRow = -1, screenRows = live.screenRows, range = moved, slop = 24f),
        )
        val endCenter = TerminalSelection.cellCenter(moved.end, 8f, 11f, 10f, 20f, topRow = -1)
        val draggedEnd = TerminalSelection.cellForPoint(
            endCenter.first + 10f, endCenter.second, 8f, 11f, 10f, 20f, -1, live, clampToEdges = true,
        )
        assertEquals(moved.end.copy(col = moved.end.col + 1), draggedEnd)
        var dragged = TerminalSelection.Range(TerminalSelection.Cell(0, 0), TerminalSelection.Cell(4, 1))
        val editStart = TerminalSelection.editsStart(dragged, TerminalSelection.Handle.START)
        assertTrue(editStart)
        dragged = TerminalSelection.moveEndpoint(dragged, editStart, TerminalSelection.Cell(6, 2), screen)
        dragged = TerminalSelection.moveEndpoint(dragged, editStart, TerminalSelection.Cell(7, 2), screen)
        assertEquals(TerminalSelection.Cell(7, 2), dragged.start)
        assertEquals(TerminalSelection.Cell(4, 1), dragged.end)
        assertEquals(word, TerminalSelection.extendWord(word, word.end, screen))
        assertEquals(word.start, TerminalSelection.extendWord(word, TerminalSelection.Cell(6, 1), screen).start)
        assertEquals(word.end, TerminalSelection.extendWord(word, TerminalSelection.Cell(0, 1), screen).start)

        buffer.setChar(1, 2, '界'.code, 0)
        val partialGlyph = TerminalSelection.Range(TerminalSelection.Cell(0, 2), TerminalSelection.Cell(1, 2))
        val wholeGlyph = TerminalSelection.alignGlyphs(partialGlyph, screen, buffer).ordered()
        assertEquals(2, wholeGlyph.right)
        assertEquals(" 界", buffer.getSelectedText(wholeGlyph.left, wholeGlyph.top, wholeGlyph.right, wholeGlyph.bottom))
        val trailingCell = TerminalSelection.Cell(2, 2)
        assertEquals(
            1, TerminalSelection.alignGlyphs(TerminalSelection.Range(trailingCell, trailingCell), screen, buffer).ordered().left,
        )
    }

    @Test fun copyRefusesStaleOrUnrelatedScreen() {
        val buffer = TerminalBuffer(8, 6, 3)
        write(buffer, 0, "abcd")
        val screen = TerminalSelection.Screen(8, 3, 0, alternate = false, epoch = 1)
        val range = TerminalSelection.Range(TerminalSelection.Cell(0, 0), TerminalSelection.Cell(3, 0))
        val fingerprint = buffer.getSelectedText(0, 0, 3, 0, true, false)
        assertEquals("abcd", fingerprint)
        val selection = TerminalSelection.Selection(range, screen, fingerprint)
        buffer.setChar(0, 0, 'Z'.code, 0)
        val rewritten = buffer.getSelectedText(0, 0, 3, 0, true, false)
        assertEquals("Zbcd", rewritten)
        assertNull(TerminalSelection.reconcile(selection, 0, screen.copy(epoch = 2), rewritten))

        val narrowed = screen.copy(columns = 7, epoch = 2)
        assertNull(TerminalSelection.reconcile(selection, 0, narrowed, fingerprint))
        val alternate = screen.copy(alternate = true, epoch = 2)
        assertNull(TerminalSelection.reconcile(selection, 0, alternate, fingerprint))
        assertNull(TerminalSelection.followOutput(range, rowsScrolled = 1, screen = alternate))

        val history = screen.copy(transcriptRows = 2, epoch = 4)
        val oldest = TerminalSelection.Range(TerminalSelection.Cell(0, -2), TerminalSelection.Cell(3, -2))
        assertNull(TerminalSelection.followOutput(oldest, rowsScrolled = 1, screen = history))
        val unreconciled = screen.copy(epoch = 2)
        assertNull(TerminalSelection.copyIfCurrent(selection, unreconciled, fingerprint, requestCurrent = true))
        assertNull(TerminalSelection.copyIfCurrent(selection, screen, fingerprint, requestCurrent = false))
        assertNull(TerminalSelection.cellForPoint(0f, 0f, 0f, 0f, cellWidth = 0f, lineHeight = 20f, topRow = 0, screen = screen, clampToEdges = true))
        assertNull(TerminalSelection.cellForPoint(
            8f, 10f, 8f, 11f, 10f, 20f, 0, screen, clampToEdges = false,
        ))

        val output = object : TerminalOutput() {
            override fun write(data: ByteArray, offset: Int, count: Int) = Unit
            override fun titleChanged(oldTitle: String?, newTitle: String?) = Unit
            override fun onBell() = Unit
            override fun onColorsChanged() = Unit
        }
        val terminal = TerminalEmulator(output, 8, 3, 8, 16, 2000, -1, 0)
        fun append(text: String) {
            val bytes = text.toByteArray()
            terminal.append(bytes, bytes.size)
        }
        val originalMapping = terminal.selectionDiscontinuity
        append("\u001b[?1049h\u001b[?1049l")
        assertFalse(terminal.isAlternateBufferActive)
        assertEquals(originalMapping + 2, terminal.selectionDiscontinuity)
        append("\u001b[2;3r\u001b[3;1H\n")
        assertEquals(originalMapping + 3, terminal.selectionDiscontinuity)
        append("\u001b[r\u001b[3;1H\n")
        assertEquals(originalMapping + 3, terminal.selectionDiscontinuity)
    }

    private fun write(buffer: TerminalBuffer, row: Int, text: String) {
        text.forEachIndexed { column, char -> buffer.setChar(column, row, char.code, 0) }
    }
}
