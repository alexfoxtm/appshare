package expo.modules.appsharemirror

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * The Match request size: only the virtual display takes one, it is bounded
 * like the viewport, and the live pane is never its source.
 */
class MirrorMatchRequestTest {
  private val studio = "22222222-2222-4222-8222-222222222222"

  private fun request(display: String?) = MirrorViewerModeRequest(
    generation = "11111111-1111-4111-8111-111111111111",
    mode = "mirror",
    display = display,
    control = false,
  )

  private fun payload(
    display: String?,
    matchSize: MirrorGeometry.Size? = null,
    viewport: MirrorViewportMessage? = null,
  ) = JSONObject(
    request(display).payload(initialStream = true, viewport = viewport, matchSize = matchSize)
      .decodeToString(),
  )

  @Test
  fun onlyTheMatchDisplayTakesASize() {
    assertEquals(390 to 700, matchRequestSize(MirrorGeometry.Size(390.0, 700.0), VIRTUAL_DISPLAY_ID))
    assertNull(matchRequestSize(MirrorGeometry.Size(390.0, 700.0), studio))
    assertNull(matchRequestSize(MirrorGeometry.Size(390.0, 700.0), null))
    assertNull(matchRequestSize(null, VIRTUAL_DISPLAY_ID))
  }

  @Test
  fun unusableSizesComposeNothing() {
    for (bad in listOf(
      MirrorGeometry.Size(0.0, 700.0),
      MirrorGeometry.Size(390.0, 0.0),
      MirrorGeometry.Size(-1.0, 700.0),
      MirrorGeometry.Size(Double.POSITIVE_INFINITY, 700.0),
      MirrorGeometry.Size(390.0, Double.NaN),
    )) {
      assertNull(matchRequestSize(bad, VIRTUAL_DISPLAY_ID))
    }
  }

  @Test
  fun roundsAndHoldsToTheWireBounds() {
    assertEquals(1 to 1, matchRequestSize(MirrorGeometry.Size(0.4, 0.4), VIRTUAL_DISPLAY_ID))
    assertEquals(
      16384 to 16384,
      matchRequestSize(MirrorGeometry.Size(20_000.0, 16_384.4), VIRTUAL_DISPLAY_ID),
    )
    assertEquals(391 to 700, matchRequestSize(MirrorGeometry.Size(390.5, 700.25), VIRTUAL_DISPLAY_ID))
  }

  @Test
  fun theBridgeShapeIsParsedAndNothingElseIs() {
    assertEquals(
      MirrorGeometry.Size(390.0, 700.0),
      parseMatchSize(mapOf("width" to 390.0, "height" to 700.0)),
    )
    assertEquals(
      MirrorGeometry.Size(390.0, 700.0),
      parseMatchSize(mapOf("width" to 390, "height" to 700)),
    )
    assertNull(parseMatchSize(null))
    assertNull(parseMatchSize("390x700"))
    assertNull(parseMatchSize(mapOf("width" to 390.0)))
    assertNull(parseMatchSize(mapOf("width" to "390", "height" to 700.0)))
  }

  @Test
  fun aControlRequestNeverCarriesTheSize() {
    // The Mac refuses w/h with the control bit: the composer drops it.
    val controlled = MirrorViewerModeRequest(
      generation = "11111111-1111-4111-8111-111111111111",
      mode = "mirror",
      display = VIRTUAL_DISPLAY_ID,
      control = true,
    ).payload(initialStream = true, matchSize = MirrorGeometry.Size(390.0, 700.0))
    val json = JSONObject(controlled.decodeToString())
    assertFalse(json.has("w"))
    assertFalse(json.has("h"))
  }

  @Test
  fun payloadCarriesTheMatchSizeAndNeverThePane() {
    val viewport = MirrorViewportMessage(333.0, 444.0, true, 60, 1920)
    val matched = payload(
      VIRTUAL_DISPLAY_ID,
      matchSize = MirrorGeometry.Size(390.0, 700.0),
      viewport = viewport,
    )
    assertEquals(390, matched.getInt("w"))
    assertEquals(700, matched.getInt("h"))
    // The pane still sizes the viewport message, not the display request.
    val studioRequest = payload(
      studio,
      matchSize = MirrorGeometry.Size(390.0, 700.0),
      viewport = viewport,
    )
    assertFalse(studioRequest.has("w"))
    assertFalse(studioRequest.has("h"))
    // No explicit size: no w/h at all, never the IME-shrunk pane.
    val unsized = payload(VIRTUAL_DISPLAY_ID, viewport = viewport)
    assertFalse(unsized.has("w"))
    assertFalse(unsized.has("h"))
    // A regrant carries no stream fields.
    val regrant = JSONObject(request(VIRTUAL_DISPLAY_ID).payload().decodeToString())
    assertFalse(regrant.has("w"))
  }
}
