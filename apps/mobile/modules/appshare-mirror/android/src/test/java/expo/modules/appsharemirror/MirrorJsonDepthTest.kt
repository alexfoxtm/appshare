package expo.modules.appsharemirror

import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Every reader of host JSON must refuse deep nesting before `org.json` parses
 * it: its parser recurses per level, so depth is JVM stack depth, and a
 * `StackOverflowError` is an `Error` that no reader's `catch (_: Exception)`
 * takes. Each cap here is several times the real shape's depth.
 *
 * The JVM test artifact of org.json has its own nesting limit, so the
 * crash-shaped payloads below only prove the readers stay null; the wiring
 * tests prove the pre-parse refusal itself, which is what Android needs.
 */
class MirrorJsonDepthTest {
  /** `[[[…]]]`: valid JSON of [depth] nested arrays, the cheap hostile shape. */
  private fun nested(depth: Int): String = "[".repeat(depth) + "]".repeat(depth)

  private fun settings(extra: String) =
    """{"settings":{"bitrate":4000000,"maxFPS":60,"captureScale":2.0}$extra}"""

  @Test
  fun hostSettingsRefusesDepthBeforeParsing() {
    // The cap 8 counts the whole text and the deep value is a root field, so 7
    // more is the boundary. The settings shape itself needs only 2.
    assertNotNull(parseMirrorHostSettings(settings(""","x":${nested(7)}""").toByteArray()))
    assertNull(parseMirrorHostSettings(settings(""","x":${nested(8)}""").toByteArray()))
  }

  @Test
  fun windowListRefusesDeepNesting() {
    // The transport admits kind 2 up to 4 MiB, so the text can carry this.
    assertNull(parseMirrorWindowList("""{"a":${nested(100_000)}}""".toByteArray()))
  }

  @Test
  fun hostSettingsRefusesDeepNesting() {
    assertNull(parseMirrorHostSettings("""{"a":${nested(100_000)}}""".toByteArray()))
  }

  @Test
  fun terminalOfferRefusesDeepNesting() {
    assertNull(HomeTerminalProtocol.parseOffer("""{"a":${nested(100_000)}}""".toByteArray()))
    assertFalse(HomeTerminalProtocol.isHarmlessWaitingList("""{"a":${nested(100_000)}}""".toByteArray()))
  }

  @Test
  fun microphoneStateRefusesDeepNesting() {
    assertNull(MirrorAudioWire.micState("""{"a":${nested(100_000)}}""".toByteArray(), "scope"))
  }

  @Test
  fun depthScannerReadsRawText() {
    assertTrue(TerminalJson.depthWithin(nested(8)))
    assertFalse(TerminalJson.depthWithin(nested(9)))
    // Braces inside a string are text, however many there are.
    assertTrue(TerminalJson.depthWithin("\"${nested(100_000)}\""))
    // An escaped quote does not end the string, and \u escapes stay text too.
    assertTrue(TerminalJson.depthWithin("""{"a":"\"${nested(100_000)}"}"""))
    assertTrue(TerminalJson.depthWithin("""{"a":"\u005b${nested(100_000)}"}"""))
    // A backslash escapes exactly one character: the string ends at the next quote.
    assertFalse(TerminalJson.depthWithin(""""\\":${nested(9)}"""))
  }
}
