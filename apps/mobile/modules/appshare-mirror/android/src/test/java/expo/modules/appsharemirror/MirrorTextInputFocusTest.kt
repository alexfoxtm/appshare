package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The typed host text-focus message: the payload names itself, so the wire
 * kind is not bound here. Malformed, oversized or foreign messages change
 * nothing, and a report that leaves text never carries a frame.
 */
class MirrorTextInputFocusTest {
  private fun decode(json: String): MirrorTextInputFocus? =
    MirrorTextInputFocusDecoder.decode(json.toByteArray())

  @Test
  fun readsTheCaretFrameInPoints() {
    assertEquals(
      MirrorTextInputFocus(
        editable = true,
        frame = MirrorTextInputFrame(x = 120.5, y = 240.0, width = 300.0, height = 22.0),
      ),
      decode("""{"type":"textInputFocus","editable":true,"frame":{"x":120.5,"y":240,"width":300,"height":22}}"""),
    )
    // A display left of the main one keeps negative points.
    assertEquals(
      MirrorTextInputFocus(
        editable = true,
        frame = MirrorTextInputFrame(x = -40.0, y = -12.0, width = 200.0, height = 18.0),
      ),
      decode("""{"type":"textInputFocus","editable":true,"frame":{"x":-40,"y":-12,"width":200,"height":18}}"""),
    )
  }

  @Test
  fun anEditableReportWithoutAFrameStillOpens() {
    assertEquals(
      MirrorTextInputFocus(editable = true, frame = null),
      decode("""{"type":"textInputFocus","editable":true}"""),
    )
    // Unknown extra keys are ignored: a newer host may add metadata.
    assertEquals(
      MirrorTextInputFocus(
        editable = true,
        frame = MirrorTextInputFrame(0.0, 0.0, 1.0, 1.0),
      ),
      decode("""{"type":"textInputFocus","editable":true,"pad":"x","frame":{"x":0,"y":0,"width":1,"height":1}}"""),
    )
  }

  @Test
  fun leavingTextKeepsNoFrame() {
    assertEquals(
      MirrorTextInputFocus(editable = false, frame = null),
      decode("""{"type":"textInputFocus","editable":false,"frame":null}"""),
    )
    assertEquals(
      MirrorTextInputFocus(editable = false, frame = null),
      decode("""{"type":"textInputFocus","editable":false}"""),
    )
    // A frame on a blur is dropped, the blur itself is kept.
    assertEquals(
      MirrorTextInputFocus(editable = false, frame = null),
      decode("""{"type":"textInputFocus","editable":false,"frame":{"x":1,"y":2,"width":3,"height":4}}"""),
    )
  }

  @Test
  fun foreignAndMalformedPayloadsAreDropped() {
    assertNull(decode("""{"type":"cursorShape","editable":true}"""))
    assertNull(decode("""{"type":"textInputFocus"}"""))
    assertNull(decode("""{"type":"textInputFocus","editable":"yes"}"""))
    assertNull(decode("""{"type":"textInputFocus","editable":1}"""))
    assertNull(decode("""{"editable":true}"""))
    assertNull(decode("[]"))
    assertNull(decode("not json"))
    // Nesting past the message's own two levels is refused before parsing.
    assertNull(decode("""{"type":"textInputFocus","editable":true,"pad":{"a":{"b":1}}}"""))
  }

  @Test
  fun aMalformedFrameIsDroppedButTheFocusSurvives() {
    // A zero-side rectangle is legal on the wire, as the Mac's own rule says.
    assertEquals(
      MirrorTextInputFocus(editable = true, frame = MirrorTextInputFrame(0.0, 0.0, 0.0, 10.0)),
      decode("""{"type":"textInputFocus","editable":true,"frame":{"x":0,"y":0,"width":0,"height":10}}"""),
    )
    assertEquals(
      MirrorTextInputFocus(editable = true, frame = null),
      decode("""{"type":"textInputFocus","editable":true,"frame":{"x":0,"y":0,"width":-2,"height":10}}"""),
    )
    assertEquals(
      MirrorTextInputFocus(editable = true, frame = null),
      decode("""{"type":"textInputFocus","editable":true,"frame":{"x":true,"y":0,"width":2,"height":10}}"""),
    )
    assertEquals(
      MirrorTextInputFocus(editable = true, frame = null),
      decode("""{"type":"textInputFocus","editable":true,"frame":{"x":0,"y":0,"width":2}}"""),
    )
    assertEquals(
      MirrorTextInputFocus(editable = true, frame = null),
      decode("""{"type":"textInputFocus","editable":true,"frame":{"x":9000000,"y":0,"width":2,"height":2}}"""),
    )
  }

  @Test
  fun aNamedKindNeedsNoType() {
    // Kind 225 names the message: the host's own decoder leaves `type`
    // optional and ignores it, and so does this one.
    assertEquals(
      MirrorTextInputFocus(editable = true, frame = null),
      MirrorTextInputFocusDecoder.decode("""{"editable":true}""".toByteArray(), namedByKind = true),
    )
    assertEquals(
      MirrorTextInputFocus(editable = false, frame = null),
      MirrorTextInputFocusDecoder.decode(
        """{"type":"other","editable":false}""".toByteArray(), namedByKind = true,
      ),
    )
    // The payload-shape route has no kind to lean on: there the type is required.
    assertNull(MirrorTextInputFocusDecoder.decode("""{"editable":true}""".toByteArray()))
  }

  @Test
  fun onlyATrulyUnknownKindOnTheMirrorLinkRoutesByShape() {
    val focus =
      """{"type":"textInputFocus","editable":true,"frame":{"x":1,"y":2,"width":3,"height":4}}"""
        .toByteArray()
    // 209 (Files) and 210 (Terminal) belong to their own links. A focus-shaped
    // payload does not make them readable on the ordinary Mirror link.
    assertEquals(209, MirrorWireKind.FILE.value)
    assertEquals(210, MirrorWireKind.TERMINAL.value)
    assertFalse(
      MirrorFocusRouting.admitsPayloadShape(
        MirrorWireKind.FILE.value, focus.size.toLong(), mirrorChannel = true,
      ),
    )
    assertFalse(
      MirrorFocusRouting.admitsPayloadShape(
        MirrorWireKind.TERMINAL.value, focus.size.toLong(), mirrorChannel = true,
      ),
    )
    // The named text-focus kind has its own path, not this one.
    assertFalse(
      MirrorFocusRouting.admitsPayloadShape(
        MirrorWireKind.TEXT_INPUT_FOCUS.value, focus.size.toLong(), mirrorChannel = true,
      ),
    )
    // A kind no contract names may route by its payload on the Mirror link only.
    assertTrue(MirrorFocusRouting.admitsPayloadShape(254, focus.size.toLong(), mirrorChannel = true))
    assertFalse(MirrorFocusRouting.admitsPayloadShape(254, focus.size.toLong(), mirrorChannel = false))
    // The payload bound is the same one the decoder reads.
    assertFalse(
      MirrorFocusRouting.admitsPayloadShape(
        254, MirrorTextInputFocusDecoder.MAX_BYTES + 1L, mirrorChannel = true,
      ),
    )
  }

  @Test
  fun thePayloadIsBounded() {
    val base = """{"type":"textInputFocus","editable":true,"pad":""""
    val padded = base + "x".repeat(MirrorTextInputFocusDecoder.MAX_BYTES - base.toByteArray().size - 2) + "\"}"
    assertEquals(MirrorTextInputFocusDecoder.MAX_BYTES, padded.toByteArray().size)
    assertEquals(MirrorTextInputFocus(editable = true, frame = null), decode(padded))
    val over = base + "x".repeat(MirrorTextInputFocusDecoder.MAX_BYTES - base.toByteArray().size - 1) + "\"}"
    assertEquals(MirrorTextInputFocusDecoder.MAX_BYTES + 1, over.toByteArray().size)
    assertNull(decode(over))
  }
}
