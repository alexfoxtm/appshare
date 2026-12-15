package expo.modules.t3nativecontrols

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class T3FoldPostureTest {
  @Test
  fun mapsBookAndTabletopFoldsToOrientedDpGeometry() {
    val book = T3FoldPosture.hingeEvent(
      orientation = "vertical",
      left = 540, top = 0, right = 560, bottom = 2400,
      originX = 40, originY = 100, density = 2f
    )
    assertEquals("vertical", book.getValue("orientation"))
    assertEquals(250f, book.getValue("x") as Float, 0.001f)
    assertEquals(-50f, book.getValue("y") as Float, 0.001f)
    assertEquals(270f, book.getValue("windowX") as Float, 0.001f)
    assertEquals(10f, book.getValue("width") as Float, 0.001f)
    assertEquals(1200f, book.getValue("height") as Float, 0.001f)

    val tabletop = T3FoldPosture.hingeEvent(
      orientation = "horizontal",
      left = 0, top = 1200, right = 1080, bottom = 1240,
      originX = 40, originY = 100, density = 2f
    )
    assertEquals("horizontal", tabletop.getValue("orientation"))
    assertEquals(-20f, tabletop.getValue("x") as Float, 0.001f)
    assertEquals(550f, tabletop.getValue("y") as Float, 0.001f)
    assertEquals(0f, tabletop.getValue("windowX") as Float, 0.001f)
    assertEquals(600f, tabletop.getValue("windowY") as Float, 0.001f)
    assertEquals(540f, tabletop.getValue("width") as Float, 0.001f)
    assertEquals(20f, tabletop.getValue("height") as Float, 0.001f)
  }

  @Test
  fun rejectsAnUnbentFoldWhateverThePostureSource() {
    assertTrue(T3FoldPosture.isAligned(hasSensor = true, bent = true, halfOpened = false))
    assertTrue(T3FoldPosture.isAligned(hasSensor = false, bent = false, halfOpened = true))
    assertFalse(T3FoldPosture.isAligned(hasSensor = true, bent = false, halfOpened = true))
    assertFalse(T3FoldPosture.isAligned(hasSensor = false, bent = true, halfOpened = false))
  }
}
