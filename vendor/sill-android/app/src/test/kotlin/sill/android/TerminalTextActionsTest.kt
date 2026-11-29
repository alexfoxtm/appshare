package sill.android

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TerminalTextActionsTest {
    @Test fun explicitActionsPreserveUnicodeAndFindWebLinks() {
        val text = "CLI output \nhttps://example.test/auth?code=abc.\nCopy 👩‍💻 and shell text\tend"
        val link = TerminalTextActions.links(text).single()
        assertEquals("https://example.test/auth?code=abc", link.url)
        assertEquals(link.url, text.substring(link.start, link.end))
        assertEquals("printf '👩‍💻'\nnext\tline", TerminalTextActions.pasteText("printf '👩‍💻'\nnext\tline"))
    }

    @Test fun untrustedSchemesControlsAndOversizedPastesAreRefused() {
        for (link in listOf("javascript:alert(1)", "file:///etc/passwd", "https://user@example.test/", "https://example.test/\nrun")) {
            assertNull(TerminalTextActions.webUrl(link))
        }
        assertTrue(TerminalTextActions.links("file:///tmp/local javascript:alert(1)").isEmpty())
        assertEquals("run[31mnext", TerminalTextActions.pasteText("run\u001b[31m\u009bnext\u0003"))
        assertNull(TerminalTextActions.pasteText("界".repeat(6000)))
        assertNull(TerminalTextActions.pasteText("x".repeat(TerminalTextActions.MAX_PASTE_BYTES + 1)))
    }
}
