package expo.modules.appsharemirror

import java.io.File
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The paste's two rules that must never regress: it reads the clipboard only
 * for the exact live presentation, and its encoded bytes fit the Mac's 32 KiB
 * waiting-input buffer beside everything already queued. Pure policy; no
 * clipboard, view or socket is involved.
 */
class HomeTerminalPasteTest {
  @Test
  fun aPasteIsAdmittedOnlyForTheLiveForegroundViewer() {
    assertTrue(
      HomeTerminalPaste.allowsInput(
        viewerActive = true, ready = true, suspended = false,
        attached = true, appActive = true, ownerCurrent = true,
      ),
    )
    // Covered, retired owner, suspended, detached, backgrounded or unopened:
    // every one of these must refuse before the clipboard is read.
    for (refused in 0 until 6) {
      assertFalse(
        "gate $refused must refuse",
        HomeTerminalPaste.allowsInput(
          viewerActive = refused != 0,
          ready = refused != 1,
          suspended = refused == 2,
          attached = refused != 3,
          appActive = refused != 4,
          ownerCurrent = refused != 5,
        ),
      )
    }
  }

  @Test
  fun thePasteCapCountsEverythingAlreadyQueued() {
    val max = HomeTerminalPaste.MAX_BYTES
    assertTrue(HomeTerminalPaste.admits(max, 0))
    assertFalse(HomeTerminalPaste.admits(max + 1, 0))
    assertTrue(HomeTerminalPaste.admits(max - 100, 100))
    assertFalse(HomeTerminalPaste.admits(max - 99, 100))
    assertFalse(HomeTerminalPaste.admits(1, max))
    assertFalse(HomeTerminalPaste.admits(0, 0))
  }

  @Test
  fun anyLineBreakOutsideBracketedPasteAsksFirst() {
    assertFalse(HomeTerminalPaste.needsConfirmation(false, "ls".toByteArray()))
    // One line plus a newline runs the moment the prompt returns: it asks too.
    assertTrue(HomeTerminalPaste.needsConfirmation(false, "ls\r".toByteArray()))
    assertTrue(HomeTerminalPaste.needsConfirmation(false, "ls\rpwd".toByteArray()))
    // A bracketed paste is inert until Enter: the program gets it whole.
    assertFalse(HomeTerminalPaste.needsConfirmation(true, "ls\rpwd\r".toByteArray()))
  }

  @Test
  fun aWindowsLineBreakIsOneLineBreak() {
    assertEquals("ls\npwd\r", HomeTerminalPaste.normalizedText("ls\r\npwd\r"))
    assertEquals(1, HomeTerminalPaste.commandsRun("ls\r".toByteArray()))
  }

  @Test
  fun theCloserIsNeverSplitAcrossFrames() {
    val text = "👍🏽".repeat(3000)
    val encoded = HomeTerminalPaste.BRACKETED_START + text.toByteArray() +
      HomeTerminalPaste.BRACKETED_END
    val frames = HomeTerminalPaste.frames(encoded)
    assertTrue(frames.size > 1)
    assertArrayEquals(encoded, frames.reduce { whole, frame -> whole + frame })
    assertTrue(frames.all { it.size <= HomeTerminalPaste.FRAME_BYTES })
    val closerStart = encoded.size - HomeTerminalPaste.BRACKETED_END.size
    var end = 0
    for (frame in frames.dropLast(1)) {
      end += frame.size
      assertFalse(
        "a frame ended inside the closer at $end",
        end > closerStart && end < closerStart + HomeTerminalPaste.BRACKETED_END.size,
      )
    }
  }

  @Test
  fun theClipboardTextIsReadOnceEncodedAndDropped() {
    val source = File(moduleRoot(), "android/src/main/java/expo/modules/appsharemirror/HomeTerminalView.kt")
      .readText()
    // One read, inside the paste path only.
    assertTrue(source.contains("CLIPBOARD_SERVICE"))
    val paste = body(source, "private fun pasteFromClipboard(")
    assertTrue(paste.contains("getItemAt(0).coerceToText"))
    // The text never leaves that call: no status event, no log, and only the
    // renderer's encoded bytes may be kept for a pending decision.
    assertFalse(paste.contains("Log."))
    assertFalse(paste.contains("onStatus"))
    assertTrue(paste.contains("PendingPaste(encoded, bracketed)"))
    assertFalse(paste.contains("PendingPaste(text"))
  }

  private fun moduleRoot(): File {
    var dir: File? = File(System.getProperty("user.dir")).absoluteFile
    while (dir != null) {
      if (File(dir, "android/src/main/java/expo/modules/appsharemirror/HomeTerminalView.kt").isFile) {
        return dir
      }
      dir = dir.parentFile
    }
    throw AssertionError("appshare-mirror module not found")
  }

  /** The body of the first declaration containing [signature], brace-matched. */
  private fun body(source: String, signature: String): String {
    val start = source.indexOf(signature)
    assertTrue("missing declaration: $signature", start >= 0)
    val open = source.indexOf('{', start)
    var depth = 0
    for (index in open until source.length) {
      when (source[index]) {
        '{' -> depth += 1
        '}' -> {
          depth -= 1
          if (depth == 0) return source.substring(open + 1, index)
        }
      }
    }
    throw AssertionError("unbalanced body: $signature")
  }
}
