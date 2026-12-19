package expo.modules.t3nativecontrols

import org.junit.Assert.assertEquals
import org.junit.Test

class T3WindowInsetsTest {
  private fun mapOf(value: Any?): Map<*, *> = value as Map<*, *>

  @Test
  fun keepsEachSourceOnItsOwnEdges() {
    val event = T3WindowInsets.event(
      systemBars = T3WindowInsets.Edges(top = 24, right = 0, bottom = 16, left = 0),
      displayCutout = T3WindowInsets.Edges(top = 0, right = 0, bottom = 0, left = 40),
      ime = T3WindowInsets.Edges(top = 0, right = 0, bottom = 300, left = 0),
      imeVisible = true,
      density = 2f
    )

    val bars = mapOf(event["systemBars"])
    assertEquals(12f, bars["top"])
    assertEquals(8f, bars["bottom"])
    assertEquals(0f, bars["left"])
    assertEquals(0f, bars["right"])

    // A left cutout is charged to the left only; the opposite edge stays at the bar's.
    val cutout = mapOf(event["displayCutout"])
    assertEquals(20f, cutout["left"])
    assertEquals(0f, cutout["right"])
    assertEquals(0f, cutout["top"])

    // The keyboard is a bottom edge: it adds nothing to the top or the sides.
    val ime = mapOf(event["ime"])
    assertEquals(150f, ime["bottom"])
    assertEquals(0f, ime["top"])
    assertEquals(0f, ime["left"])
    assertEquals(0f, ime["right"])
    assertEquals(true, event["imeVisible"])
  }

  @Test
  fun aRightCutoutStaysOnTheRight() {
    val event = T3WindowInsets.event(
      systemBars = T3WindowInsets.Edges(top = 0, right = 0, bottom = 0, left = 0),
      displayCutout = T3WindowInsets.Edges(top = 0, right = 40, bottom = 0, left = 0),
      ime = T3WindowInsets.Edges(top = 0, right = 0, bottom = 0, left = 0),
      imeVisible = false,
      density = 1f
    )
    val cutout = mapOf(event["displayCutout"])
    assertEquals(40f, cutout["right"])
    assertEquals(0f, cutout["left"])
  }
}
