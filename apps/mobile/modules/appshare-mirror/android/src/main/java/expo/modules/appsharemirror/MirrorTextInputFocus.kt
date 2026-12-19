package expo.modules.appsharemirror

import kotlin.math.abs
import org.json.JSONObject

/** A caret frame in the shared display's or window's own points. */
data class MirrorTextInputFrame(
  val x: Double,
  val y: Double,
  val width: Double,
  val height: Double,
)

/**
 * The Mac's text focus: whether the shared display or window has
 * editable text focused, and the caret's frame in that content's own points
 * (the space the Mac's pointer positions use). A report that leaves text
 * carries no frame.
 */
data class MirrorTextInputFocus(
  val editable: Boolean,
  val frame: MirrorTextInputFrame?,
)

/**
 * Decodes the host's text-focus message `{"type":"textInputFocus",
 * "editable":…,"frame":{…}}` (`TextInputFocus.swift` on the Mac).
 *
 * The wire kind is not bound here: the payload names itself with `type`, so a
 * kind this build's enum does not know yet is still routed to the focus lane
 * by its content. [namedByKind] is for a caller that already knows from the
 * kind: the host's own decoder then leaves `type` optional and ignores it.
 * Unknown extra keys are ignored, but every field read must be present and
 * well typed, and the payload is bounded, so a malformed or oversized
 * message changes nothing.
 */
internal object MirrorTextInputFocusDecoder {
  const val MAX_BYTES = 512
  const val TYPE = "textInputFocus"

  fun decode(payload: ByteArray, namedByKind: Boolean = false): MirrorTextInputFocus? = try {
    require(payload.size <= MAX_BYTES)
    val text = payload.decodeToString(throwOnInvalidSequence = true)
    require(TerminalJson.depthWithin(text, maxDepth = 2))
    val json = JSONObject(text)
    if (!namedByKind) require(json.get("type") == TYPE)
    val editable = json.get("editable") as? Boolean ?: throw IllegalArgumentException("editable")
    // The focus is the claim; the frame only places the caret. A frame that
    // is present but malformed is dropped, never the focus itself, and a
    // report that leaves text keeps no frame.
    val frame = if (editable) parseFrame(json.opt("frame")) else null
    MirrorTextInputFocus(editable, frame)
  } catch (_: Exception) {
    null
  }

  private fun parseFrame(value: Any?): MirrorTextInputFrame? = try {
    val frame = value as? JSONObject ?: throw IllegalArgumentException("frame")

    fun number(key: String): Double {
      val raw = frame.get(key) as? Number ?: throw IllegalArgumentException(key)
      val double = raw.toDouble()
      require(double.isFinite() && abs(double) <= 1_000_000)
      return double
    }
    val x = number("x")
    val y = number("y")
    val width = number("width")
    val height = number("height")
    // The Mac's own rule: a zero-side rectangle is legal, a negative side is not.
    if (width >= 0 && height >= 0) MirrorTextInputFrame(x, y, width, height) else null
  } catch (_: Exception) {
    null
  }
}

/**
 * The payload-shape route into the focus lane, for a host kind this build's
 * enum does not name. Only the ordinary Mirror link qualifies, and only for a
 * truly unknown kind: a known kind that belongs to another channel (209
 * Files, 210 Terminal) is refused here before any payload is read, so its
 * bytes can never be mistaken for focus.
 */
internal object MirrorFocusRouting {
  fun admitsPayloadShape(wireKind: Int, length: Long, mirrorChannel: Boolean): Boolean =
    mirrorChannel && MirrorWireKind.fromWire(wireKind) == null &&
      length in 1..MirrorTextInputFocusDecoder.MAX_BYTES.toLong()
}
