package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.round

/**
 * Test vectors from §8 of the spec. `coverZoom`, `maxZoom` and the pan
 * limits at cover, from §5, plus the pinch, same-shape and near-cover
 * vectors. The TypeScript core carries the same vectors; both sides must
 * agree on every device.
 */
class MirrorGeometryTest {
  @Test
  fun autoStartFillsANearShapeAndFitsAFarOne() {
    val mac = MirrorGeometry.Size(1512.0, 945.0)
    // The same vectors as the TypeScript core's startAt=auto case.
    assertTrue(MirrorGeometry.startsFilled("auto", MirrorGeometry.Size(1024.0, 768.0), mac))
    assertFalse(MirrorGeometry.startsFilled("auto", MirrorGeometry.Size(360.0, 780.0), mac))
    assertFalse(MirrorGeometry.startsFilled("auto", MirrorGeometry.Size.ZERO, mac))
    assertTrue(MirrorGeometry.startsFilled("cover", MirrorGeometry.Size(360.0, 780.0), mac))
    assertFalse(MirrorGeometry.startsFilled("fit", MirrorGeometry.Size(1024.0, 768.0), mac))
  }

  @Test
  fun autoStartFillsTheGalaxyInnerScreenButNotItsCover() {
    val mac = MirrorGeometry.Size(1440.0, 900.0)
    // The near-square inner screen: a fit leaves a quarter of the height
    // black above and below, and a fill cuts only the Mac's sides.
    val inner = MirrorGeometry.Size(752.0, 800.0)
    assertEquals(1.7021, r4(MirrorGeometry.coverZoom(inner, mac)), 0.0)
    assertTrue(MirrorGeometry.cropsSidesOnly(inner, mac))
    assertTrue(MirrorGeometry.startsFilled("auto", inner, mac))
    // The narrow cover display would lose most of the Mac's width: it fits.
    val cover = MirrorGeometry.Size(360.0, 650.0)
    assertEquals(2.8889, r4(MirrorGeometry.coverZoom(cover, mac)), 0.0)
    assertTrue(MirrorGeometry.cropsSidesOnly(cover, mac))
    assertFalse(MirrorGeometry.startsFilled("auto", cover, mac))
    // A tall phone: the same side crop, past the limit.
    assertFalse(MirrorGeometry.startsFilled("auto", MirrorGeometry.Size(393.0, 660.0), mac))
  }

  @Test
  fun autoStartKeepsTheConservativeLimitWhenFillingWouldCropTheMenuBar() {
    val mac = MirrorGeometry.Size(1440.0, 900.0)
    // Wider than the picture: a fill crops top and bottom, where the Mac's
    // menu bar and Dock live. 1.2 stays the limit.
    val wide = MirrorGeometry.Size(1600.0, 800.0)
    assertFalse(MirrorGeometry.cropsSidesOnly(wide, mac))
    assertEquals(1.25, r4(MirrorGeometry.coverZoom(wide, mac)), 0.0)
    assertEquals(MirrorGeometry.AUTO_FILL_COVER, MirrorGeometry.autoFillCover(wide, mac), 0.0)
    assertFalse(MirrorGeometry.startsFilled("auto", wide, mac))
    // The same shape under the threshold still fills.
    assertTrue(
      MirrorGeometry.startsFilled("auto", MirrorGeometry.Size(1376.0, 944.0), mac),
    )
    // A side-only crop fills well past the sliver: 1.6 here, and the exact
    // 2.0 side limit still fills; past it, fits.
    val sides = MirrorGeometry.Size(800.0, 800.0)
    assertEquals(1.6, r4(MirrorGeometry.coverZoom(sides, mac)), 0.0)
    assertTrue(MirrorGeometry.startsFilled("auto", sides, mac))
    val atLimit = MirrorGeometry.Size(640.0, 800.0)
    assertEquals(2.0, r4(MirrorGeometry.coverZoom(atLimit, mac)), 0.0)
    assertTrue(MirrorGeometry.startsFilled("auto", atLimit, mac))
    val past = MirrorGeometry.Size(400.0, 1000.0)
    assertEquals(4.0, r4(MirrorGeometry.coverZoom(past, mac)), 0.0)
    assertFalse(MirrorGeometry.startsFilled("auto", past, mac))
  }

  private fun r1(value: Double): Double = round(value * 10) / 10
  private fun r4(value: Double): Double = round(value * 10000) / 10000

  private fun checkRow(
    pane: MirrorGeometry.Size,
    picture: MirrorGeometry.Size,
    fittedWidth: Double,
    fittedHeight: Double,
    coverZoom: Double,
    maxZoom: Double,
    limitX: Double,
    limitY: Double,
  ) {
    val fitted = MirrorGeometry.fittedSize(pane, picture)
    assertEquals(fittedWidth, r1(fitted.width), 0.0)
    assertEquals(fittedHeight, r1(fitted.height), 0.0)
    val cover = MirrorGeometry.coverZoom(pane, picture)
    assertEquals(coverZoom, r4(cover), 0.0)
    assertEquals(maxZoom, r4(MirrorGeometry.maxZoom(cover)), 0.0)
    val limits = MirrorGeometry.panLimits(pane, fitted, cover)
    assertEquals(limitX, r1(limits.x), 0.0)
    assertEquals(limitY, r1(limits.y), 0.0)
    // §5.2: the ceiling is always five times the cover.
    assertEquals(MirrorGeometry.MAGNIFY, r4(MirrorGeometry.maxZoom(cover) / cover), 0.0)
  }

  @Test fun iPhonePortrait() {
    checkRow(size(393, 660), size(1440, 900), 393.0, 245.6, 2.687, 13.4351, 331.5, 0.0)
  }

  @Test fun iPhoneLandscape() {
    checkRow(size(760, 340), size(1440, 900), 544.0, 340.0, 1.3971, 6.9853, 0.0, 67.5)
  }

  @Test fun iPadLandscape() {
    checkRow(size(1376, 944), size(1440, 900), 1376.0, 860.0, 1.0977, 5.4884, 67.2, 0.0)
  }

  @Test fun iPadSameShape() {
    checkRow(size(1376, 944), size(1376, 944), 1376.0, 944.0, 1.0, 5.0, 0.0, 0.0)
  }

  @Test fun galaxyFoldInner() {
    checkRow(size(752, 800), size(1440, 900), 752.0, 470.0, 1.7021, 8.5106, 264.0, 0.0)
  }

  @Test fun galaxyFoldCoverDisplay() {
    checkRow(size(360, 650), size(1440, 900), 360.0, 225.0, 2.8889, 14.4444, 340.0, 0.0)
  }

  @Test fun iPhonePortraitTallWindow() {
    checkRow(size(393, 660), size(600, 1300), 304.6, 660.0, 1.2902, 6.4508, 0.0, 95.8)
  }

  @Test fun iPadLandscape16910Screen() {
    checkRow(size(1376, 944), size(3024, 1964), 1376.0, 893.7, 1.0563, 5.2816, 38.7, 0.0)
  }

  @Test fun nearSquareScreen() {
    checkRow(size(1000, 1000), size(1010, 1000), 1000.0, 990.1, 1.01, 5.05, 5.0, 0.0)
  }

  @Test fun pinchVector() {
    val pane = size(393, 660)
    val picture = size(1440, 900)
    val fitted = MirrorGeometry.fittedSize(pane, picture)
    val max = MirrorGeometry.maxZoom(MirrorGeometry.coverZoom(pane, picture))
    val step = MirrorGeometry.pinchStep(
      zoom = 1.0, pan = MirrorGeometry.Point.ZERO, pane = pane, fitted = fitted, maxZoom = max,
      from = MirrorGeometry.Point(100.0, 200.0), to = MirrorGeometry.Point(100.0, 200.0),
      factor = 2.0,
    )
    assertEquals(2.0, step.zoom, 0.0)
    // The raw pan is (96.5, 130); the y limit at zoom 2 is 0.
    assertEquals(96.5, r1(step.pan.x), 0.0)
    assertEquals(0.0, step.pan.y, 0.0)
  }

  @Test fun sameShapeVector() {
    val pane = size(1376, 944)
    val picture = size(1376, 944)
    val fitted = MirrorGeometry.fittedSize(pane, picture)
    val cover = MirrorGeometry.coverZoom(pane, picture)
    assertEquals(1.0, cover, 0.0)
    assertEquals(5.0, MirrorGeometry.maxZoom(cover), 0.0)
    val limits = MirrorGeometry.panLimits(pane, fitted, 2.0)
    assertEquals(MirrorGeometry.Point(688.0, 472.0), limits)
    assertEquals(5.0, MirrorGeometry.clampZoom(9.0, 5.0), 0.0)
  }

  @Test fun settleBands() {
    // Below 1.02 settles to fit — the first rule wins when both apply.
    assertEquals(1.0, MirrorGeometry.settleZoom(1.019, 1.0), 0.0)
    assertEquals(1.0, MirrorGeometry.settleZoom(1.015, 1.01), 0.0)
    // Inside 2% above the cover settles to the cover.
    assertEquals(1.5, MirrorGeometry.settleZoom(1.51, 1.5), 0.0)
    assertEquals(2.0, MirrorGeometry.settleZoom(2.0, 1.01), 0.0)
  }

  @Test fun degenerateInputsDrawNothing() {
    val picture = size(1440, 900)
    assertEquals(1.0, MirrorGeometry.coverZoom(MirrorGeometry.Size.ZERO, picture), 0.0)
    assertEquals(
      MirrorGeometry.Size.ZERO,
      MirrorGeometry.fittedSize(MirrorGeometry.Size(0.0, 660.0), picture),
    )
    assertEquals(
      1.0,
      MirrorGeometry.coverZoom(MirrorGeometry.Size(Double.NaN, 660.0), picture),
      0.0,
    )
  }

  @Test fun fittedEdgeTapsAreInside() {
    // 393 dp wide pane, 1440 px picture: the fitted width is 392.99999999999994,
    // so an exactly-on-edge tap lands a few ulps outside the frame.
    val pane = size(393, 759)
    val picture = size(1440, 900)
    val fitted = MirrorGeometry.fittedSize(pane, picture)
    assertTrue("the fit edge really is not exactly 393: ${fitted.width}", fitted.width < 393.0)
    val middle = pane.height / 2
    val left = MirrorGeometry.frameFraction(
      MirrorGeometry.Point(0.0, middle), pane, picture, 1.0, MirrorGeometry.Point.ZERO,
    )!!
    val right = MirrorGeometry.frameFraction(
      MirrorGeometry.Point(pane.width, middle), pane, picture, 1.0, MirrorGeometry.Point.ZERO,
    )!!
    assertTrue("the near fit edge really is a few ulps out: ${left.x}", left.x < 0.0)
    assertTrue("the far fit edge really is a few ulps out: ${right.x}", right.x > 1.0)
    assertTrue(MirrorGeometry.isInsideFrame(left))
    assertTrue(MirrorGeometry.isInsideFrame(right))
    // The letterbox above the picture is still outside.
    val bar = MirrorGeometry.frameFraction(
      MirrorGeometry.Point(pane.width / 2, 0.0), pane, picture, 1.0, MirrorGeometry.Point.ZERO,
    )!!
    assertFalse(MirrorGeometry.isInsideFrame(bar))
  }

  @Test fun oneUlpPastTheEdgeIsInside() {
    val ulp = Math.ulp(1.0)
    assertTrue(MirrorGeometry.isInsideFrame(MirrorGeometry.Point(-ulp, 0.5)))
    assertTrue(MirrorGeometry.isInsideFrame(MirrorGeometry.Point(1.0 + ulp, 0.5)))
    assertTrue(MirrorGeometry.isInsideFrame(MirrorGeometry.Point(0.5, -ulp)))
    assertTrue(MirrorGeometry.isInsideFrame(MirrorGeometry.Point(0.5, 1.0 + ulp)))
    // A real miss is still a miss.
    assertFalse(MirrorGeometry.isInsideFrame(MirrorGeometry.Point(-1e-6, 0.5)))
    assertFalse(MirrorGeometry.isInsideFrame(MirrorGeometry.Point(1.0 + 1e-6, 0.5)))
    assertFalse(MirrorGeometry.isInsideFrame(MirrorGeometry.Point(0.5, -1e-6)))
    assertFalse(MirrorGeometry.isInsideFrame(MirrorGeometry.Point(0.5, 1.0 + 1e-6)))
  }

  @Test fun farEdgeNamesTheLastPixelCentre() {
    val picture = size(1440, 900)
    val far = MirrorGeometry.clampToFrame(MirrorGeometry.Point(1.0, 1.0), picture)
    assertEquals((1440 - 0.5) / 1440, far.x, 0.0)
    assertEquals((900 - 0.5) / 900, far.y, 0.0)
    // Without a known picture the same convention holds with the documented cap.
    assertEquals(
      MirrorGeometry.Point(1.0 - 1e-9, 1.0 - 1e-9),
      MirrorGeometry.clampToFrame(MirrorGeometry.Point(1.0, 1.0)),
    )
    // The press stores the clamped point, so no pointer ever sends exactly 1.
    val press = MirrorPress()
    assertEquals(far, press.begin(MirrorGeometry.Point(1.0, 1.0), picture))
    assertEquals(far, press.release(null, picture))
  }

  private fun size(width: Int, height: Int): MirrorGeometry.Size =
    MirrorGeometry.Size(width.toDouble(), height.toDouble())

  @Test fun frameFractionsAndScrollDeltas() {
    // Picture 1000×500 in a 1000×1000 pane: the picture fills the width and
    // centres vertically, so y 0…0.25 and 0.75…1 are letterbox bars.
    val pane = size(1000, 1000)
    val picture = size(1000, 500)
    fun at(x: Int, y: Int): MirrorGeometry.Point? =
      MirrorGeometry.frameFraction(
        MirrorGeometry.Point(x.toDouble(), y.toDouble()),
        pane, picture, 1.0, MirrorGeometry.Point.ZERO,
      )
    // A touch at (500, 100) maps to (0.5, -0.3): outside, sends nothing.
    val bar = at(500, 100)!!
    assertEquals(0.5, r4(bar.x), 0.0)
    assertEquals(-0.3, r4(bar.y), 0.0)
    assertFalse(MirrorGeometry.isInsideFrame(bar))
    // A touch at (500, 500) maps to (0.5, 0.5): inside.
    val mid = at(500, 500)!!
    assertEquals(0.5, r4(mid.x), 0.0)
    assertEquals(0.5, r4(mid.y), 0.0)
    assertTrue(MirrorGeometry.isInsideFrame(mid))
    // Edges count as inside.
    assertTrue(MirrorGeometry.isInsideFrame(MirrorGeometry.Point(0.0, 1.0)))
    // A drag to (500, 100) clamps the move to (0.5, 0).
    assertEquals(
      MirrorGeometry.Point(0.5, 0.0),
      MirrorGeometry.clampToFrame(MirrorGeometry.Point(0.5, -0.3)),
    )
    // A scroll from (500, 600) to (500, 400) carries dy -0.4.
    val scroll = MirrorGeometry.frameScroll(at(500, 600)!!, at(500, 400)!!)
    assertEquals(0.5, r4(scroll.x), 0.0)
    assertEquals(0.5, r4(scroll.y), 0.0)
    assertEquals(0.0, scroll.dx, 0.0)
    assertEquals(-0.4, r4(scroll.dy), 0.0)
    // Undrawable geometry gives null, not NaN.
    assertEquals(
      null,
      MirrorGeometry.frameFraction(
        MirrorGeometry.Point(1.0, 1.0),
        MirrorGeometry.Size.ZERO, picture, 1.0, MirrorGeometry.Point.ZERO,
      ),
    )
  }

  @Test fun pressRules() {
    // Picture 1000×500 in a 1000×1000 pane, zoom 1.
    val pane = size(1000, 1000)
    val picture = size(1000, 500)
    fun at(x: Int, y: Int): MirrorGeometry.Point? =
      MirrorGeometry.frameFraction(
        MirrorGeometry.Point(x.toDouble(), y.toDouble()),
        pane, picture, 1.0, MirrorGeometry.Point.ZERO,
      )
    val press = MirrorPress()
    assertFalse(press.isDown)
    // A down outside the frame opens nothing and sends nothing for life.
    assertEquals(null, press.begin(at(500, 100)))
    assertFalse(press.isDown)
    assertEquals(null, press.move(at(500, 500)))
    assertEquals(null, press.release(at(500, 500)))
    // A down at (500, 500) opens at (0.5, 0.5).
    assertEquals(MirrorGeometry.Point(0.5, 0.5), press.begin(at(500, 500)))
    assertTrue(press.isDown)
    // A second begin changes nothing.
    assertEquals(null, press.begin(at(600, 520)))
    // A move to (600, 520) follows at (0.6, 0.54).
    assertEquals(MirrorGeometry.Point(0.6, 0.54), press.move(at(600, 520)))
    // A nil move (pane collapsed) sends nothing and keeps the cache.
    assertEquals(null, press.move(null))
    assertTrue(press.isDown)
    // Release with nil raw uses the cache: one leftUp at (0.6, 0.54).
    assertEquals(MirrorGeometry.Point(0.6, 0.54), press.release(null))
    assertFalse(press.isDown)
    // A second release sends nothing.
    assertEquals(null, press.release(at(500, 500)))
  }

}
