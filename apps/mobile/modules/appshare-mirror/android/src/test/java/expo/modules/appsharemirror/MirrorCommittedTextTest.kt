package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * One committed string becomes the ordered events the Mac accepts: bounded
 * text runs cut only between grapheme clusters, HID taps for the characters
 * text cannot carry, and a refused unit dropped alone.
 */
class MirrorCommittedTextTest {
  private fun texts(events: List<MirrorControlEvent>): List<String> =
    events.filterIsInstance<MirrorControlEvent.Text>().map { it.value }

  private fun tags(events: List<MirrorControlEvent>): List<String> = events.map {
    when (it) {
      is MirrorControlEvent.Text -> "t:${it.value}"
      is MirrorControlEvent.Key -> "k:${it.hidUsage}:${if (it.down) 1 else 0}"
      is MirrorControlEvent.Pointer, is MirrorControlEvent.Scroll -> "other"
    }
  }

  /** Every text event is one the wire admits, and no event crosses the limits. */
  private fun checkWire(events: List<MirrorControlEvent>) {
    for (event in events) {
      event.payload("11111111-1111-4111-8111-111111111111")
      if (event is MirrorControlEvent.Text) {
        assertTrue(
          event.value.codePointCount(0, event.value.length) <= MirrorControlEvent.MAX_TEXT_CODE_POINTS)
        assertTrue(event.value.toByteArray(Charsets.UTF_8).size <= MirrorControlEvent.MAX_TEXT_BYTES)
      }
    }
  }

  @Test
  fun shortTextStaysOneEvent() {
    assertEquals(listOf("hello"), texts(MirrorCommittedText.events("hello")))
  }

  @Test
  fun longAsciiSplitsAtTheCodePointLimit() {
    val text = "a".repeat(5_000)
    val events = MirrorCommittedText.events(text)
    assertEquals(listOf(1_024, 1_024, 1_024, 1_024, 904), texts(events).map { it.length })
    assertEquals(text, texts(events).joinToString(""))
    checkWire(events)
  }

  @Test
  fun longEmojiSplitsAtTheByteLimit() {
    // 1,024 four-byte emoji are exactly 4,096 bytes; one more starts a run.
    val text = "🙂".repeat(1_025)
    val pieces = texts(MirrorCommittedText.events(text))
    assertEquals(listOf(1_024, 1), pieces.map { it.codePointCount(0, it.length) })
    assertEquals(text, pieces.joinToString(""))
  }

  @Test
  fun neverSplitsInsideAGraphemeCluster() {
    val cases = listOf(
      "a".repeat(1_023) + "🇺🇸", // flag: two regional indicators
      "a".repeat(1_023) + "e\u0301", // base plus combining mark
      "a".repeat(1_022) + "👨‍👩‍👧", // ZWJ sequence
      "a".repeat(1_023) + "👍🏽", // skin tone
    )
    for (text in cases) {
      val pieces = texts(MirrorCommittedText.events(text))
      assertEquals(text, pieces.joinToString(""))
      // A cut inside a cluster would leave its tail at the start of a later piece.
      for (piece in pieces.drop(1)) {
        assertTrue(
          "piece starts with a cluster tail: $piece",
          piece.first().code !in 0x0300..0x036F &&
            piece.first().code !in 0x1F1E6..0x1F1FF &&
            piece.first() != '\u200D' && piece.first().code !in 0x1F3FB..0x1F3FF,
        )
      }
    }
  }

  @Test
  fun refusedUnitIsDroppedAlone() {
    assertEquals(listOf("ab"), texts(MirrorCommittedText.events("a\u0000b")))
    assertEquals(listOf("ab"), texts(MirrorCommittedText.events("a\u2028b")))
    assertEquals(listOf("ab"), texts(MirrorCommittedText.events("a\uD800b")))
    // A private-use function key rides one cluster with its neighbour; only it goes.
    assertEquals(listOf("ab"), texts(MirrorCommittedText.events("a\uF700b")))
  }

  @Test
  fun textRefusedKeysTravelAsHidPairsInOrder() {
    val scope = "11111111-1111-4111-8111-111111111111"
    assertEquals(
      listOf("t:ab", "k:40:1", "k:40:0", "t:cd"),
      tags(MirrorCommittedText.events("ab\ncd")),
    )
    assertEquals(
      listOf("t:a", "k:40:1", "k:40:0", "t:b"),
      tags(MirrorCommittedText.events("a\r\nb")),
    )
    assertEquals(
      listOf("k:43:1", "k:43:0", "k:42:1", "k:42:0", "k:76:1", "k:76:0"),
      tags(MirrorCommittedText.events("\t\u0008\u007f")),
    )
    for (event in MirrorCommittedText.events("x\ny\tz")) {
      event.payload(scope)
    }
  }
}
