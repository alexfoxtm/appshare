package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * The per-sample transform: its numbers must be the geometry the touch model
 * uses, and a sample that changes nothing must not invalidate the surface a
 * second time.
 */
class MirrorSurfaceTransformTest {
  private val pane = MirrorGeometry.Size(400.0, 800.0)
  private val picture = MirrorGeometry.Size(1440.0, 900.0)
  private val density = 3.0f

  @Test
  fun theNumbersAreTheGeometryTheTouchModelUses() {
    val transform = MirrorSurfaceTransform()
    val fitted = MirrorGeometry.fittedSize(pane, picture)
    val zoom = 2.5
    val pan = MirrorGeometry.Point(12.0, -7.0)
    assertEquals(
      MirrorSurfaceTransform.Change.CHANGED,
      transform.compute(pane, picture, zoom, pan.x, pan.y, density),
    )
    assertEquals((fitted.width * zoom / pane.width).toFloat(), transform.scaleX, 0f)
    assertEquals((fitted.height * zoom / pane.height).toFloat(), transform.scaleY, 0f)
    assertEquals((pane.width * density / 2).toFloat(), transform.centerX, 0f)
    assertEquals((pane.height * density / 2).toFloat(), transform.centerY, 0f)
    assertEquals((pan.x * density).toFloat(), transform.translateX, 0f)
    assertEquals((pan.y * density).toFloat(), transform.translateY, 0f)
  }

  @Test
  fun aRepeatedSampleDoesNotInvalidateAgain() {
    val transform = MirrorSurfaceTransform()
    assertEquals(
      MirrorSurfaceTransform.Change.CHANGED,
      transform.compute(pane, picture, 2.0, 10.0, 5.0, density),
    )
    // The touch panel often reports the same geometry twice in one display
    // frame: the second one must be a no-op, not another invalidate.
    repeat(100) {
      assertEquals(
        MirrorSurfaceTransform.Change.UNCHANGED,
        transform.compute(pane, picture, 2.0, 10.0, 5.0, density),
      )
    }
  }

  @Test
  fun everyDistinctSampleInvalidatesExactlyOnce() {
    val transform = MirrorSurfaceTransform()
    var changed = 0
    var zoom = 1.0
    repeat(1_000) {
      zoom += 0.001
      if (transform.compute(pane, picture, zoom, zoom / 2, 0.0, density) ==
        MirrorSurfaceTransform.Change.CHANGED
      ) changed += 1
    }
    assertEquals(1_000, changed)
  }

  @Test
  fun aLostPictureIsClearedOnceAndNotPerSample() {
    val transform = MirrorSurfaceTransform()
    // Nothing to draw yet: there is no matrix to reset.
    assertEquals(
      MirrorSurfaceTransform.Change.UNCHANGED,
      transform.compute(pane, null, 1.0, 0.0, 0.0, density),
    )
    assertEquals(
      MirrorSurfaceTransform.Change.CHANGED,
      transform.compute(pane, picture, 1.0, 0.0, 0.0, density),
    )
    assertEquals(
      MirrorSurfaceTransform.Change.INVALID,
      transform.compute(pane, null, 1.0, 0.0, 0.0, density),
    )
    repeat(10) {
      assertEquals(
        MirrorSurfaceTransform.Change.UNCHANGED,
        transform.compute(pane, null, 1.0, 0.0, 0.0, density),
      )
    }
  }

  @Test
  fun aDensityChangeRedrawsEvenWhenEveryDpInputIsUnchanged() {
    val transform = MirrorSurfaceTransform()
    assertEquals(
      MirrorSurfaceTransform.Change.CHANGED,
      transform.compute(pane, picture, 2.0, 10.0, 5.0, density),
    )
    // A proportional display switch keeps the pane, the picture, the zoom and
    // the pan; only the density moves. The pivot and the translation are
    // pixels, so the matrix differs and must be drawn again.
    assertEquals(
      MirrorSurfaceTransform.Change.CHANGED,
      transform.compute(pane, picture, 2.0, 10.0, 5.0, density * 2),
    )
  }
}
