package sill.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Keyboard show and hide for a shared window and for the full picture. The Mac's size is not in here. */
class KeyboardPictureTest {
    @Test
    fun sharedWindowFillsTheWidthAboveTheKeyboardAndRestoresTheFullFit() {
        showAndHide(PictureBox(0f, 80f, 1080f, 480f), PictureBox(160f, 0f, 920f, 1000f), 0.92f)
    }

    @Test
    fun fullWindowFillsTheWidthAboveTheKeyboardAndRestoresTheFullFit() {
        showAndHide(PictureBox(0f, 24f, 800f, 280f), PictureBox(40f, 0f, 760f, 900f), 0.2f)
    }

    private fun showAndHide(slot: PictureBox, closed: PictureBox, caret: Float) {
        val open = KeyboardPicture.frame(slot, 1920, 1080, true, caret, closed)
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
