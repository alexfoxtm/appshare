package expo.modules.appsharemirror

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * The Match request size rule: only "Match this device" takes a size, the
 * resting picture slot when JS laid one out and the live pane otherwise. The
 * input viewport (kind 9) always keeps the drawn pane.
 */
class MirrorMatchRequestTest {
  private val studio = "22222222-2222-4222-8222-222222222222"
  private val pane = MirrorGeometry.Size(333.0, 444.0)
  private val resting = MirrorGeometry.Size(390.0, 700.0)

  private fun request(display: String?, control: Boolean? = null) =
    MirrorViewerModeRequest(
      generation = "11111111-1111-4111-8111-111111111111",
      mode = "mirror",
      display = display,
      control = control,
    )

  private fun payload(
    display: String?,
    matchSize: MirrorGeometry.Size? = null,
    pane: MirrorGeometry.Size? = this.pane,
  ): JSONObject {
    val stream = MirrorStreamPreferences.resolve(0, 0)!!
    return JSONObject(request(display).payload(stream, pane, matchSize).decodeToString())
  }

  @Test
  fun onlyMatchTakesASize() {
    assertEquals(resting, matchRequestSize(resting, pane, VIRTUAL_DISPLAY_ID))
    assertNull(matchRequestSize(resting, pane, studio))
    assertNull(matchRequestSize(resting, pane, null))
  }

  @Test
  fun theRestingSlotWinsAndThePaneIsTheFallback() {
    assertEquals(resting, matchRequestSize(resting, pane, VIRTUAL_DISPLAY_ID))
    assertEquals(pane, matchRequestSize(null, pane, VIRTUAL_DISPLAY_ID))
    assertNull(matchRequestSize(null, null, VIRTUAL_DISPLAY_ID))
  }

  @Test
  fun anUnusableSizeSendsNothing() {
    for (
      bad in listOf(
        MirrorGeometry.Size(0.0, 700.0),
        MirrorGeometry.Size(390.0, 0.0),
        MirrorGeometry.Size(-1.0, 700.0),
        MirrorGeometry.Size(Double.POSITIVE_INFINITY, 700.0),
        MirrorGeometry.Size(390.0, Double.NaN),
      )
    ) {
      assertNull(matchRequestSize(bad, null, VIRTUAL_DISPLAY_ID))
    }
  }

  @Test
  fun theWireBoundsHold() {
    assertEquals(
      MirrorGeometry.Size(1.0, 1.0),
      matchRequestSize(MirrorGeometry.Size(0.4, 0.4), null, VIRTUAL_DISPLAY_ID),
    )
    assertEquals(
      MirrorGeometry.Size(16384.0, 16384.0),
      matchRequestSize(MirrorGeometry.Size(20_000.0, 16_384.4), null, VIRTUAL_DISPLAY_ID),
    )
  }

  @Test
  fun theMatchPayloadCarriesTheRestingSlotNeverThePane() {
    val matched = payload(VIRTUAL_DISPLAY_ID, matchSize = resting)
    assertEquals(390, matched.getInt("w"))
    assertEquals(700, matched.getInt("h"))
    // No resting slot: the live pane is the fallback, as before.
    val unsized = payload(VIRTUAL_DISPLAY_ID)
    assertEquals(333, unsized.getInt("w"))
    assertEquals(444, unsized.getInt("h"))
    // A physical display never takes a size.
    val physical = payload(studio, matchSize = resting)
    assertFalse(physical.has("w"))
    assertFalse(physical.has("h"))
  }

  @Test
  fun aControlRequestNeverCarriesTheSize() {
    val json =
      JSONObject(request(VIRTUAL_DISPLAY_ID, control = true).payload(null, pane, resting).decodeToString())
    assertFalse(json.has("w"))
    assertFalse(json.has("h"))
  }

  @Test
  fun kind9StillCarriesTheDrawnPane() {
    val viewport = mirrorViewportMessage(pane, localCursor = true, fps = 60)!!
    assertEquals(333.0, viewport.width, 0.0)
    assertEquals(444.0, viewport.height, 0.0)
  }
}
