package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Test
import kotlin.math.round

/**
 * Test vectors from §8 of the spec. `coverZoom`, `maxZoom` and the pan
 * limits at cover, from §5, plus the pinch, same-shape and near-cover
 * vectors. The TypeScript core carries the same vectors; both sides must
 * agree on every device.
 */
class MirrorGeometryTest {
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

  private fun size(width: Int, height: Int): MirrorGeometry.Size =
    MirrorGeometry.Size(width.toDouble(), height.toDouble())
}
