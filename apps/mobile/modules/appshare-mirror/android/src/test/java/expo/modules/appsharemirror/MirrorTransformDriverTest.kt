package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * Counts what reaches the surface: one draw and one invalidate per distinct
 * sample, nothing for a duplicate, and one identity draw when the picture is
 * lost. The TextureView cannot run on a plain JVM, so the target is the seam.
 */
class MirrorTransformDriverTest {
  private class CountingTarget : MirrorTransformTarget {
    var draws = 0
    var invalidates = 0
    var last: MirrorSurfaceTransform? = null

    override fun draw(transform: MirrorSurfaceTransform) {
      draws += 1
      last = transform
    }

    override fun invalidate() {
      invalidates += 1
    }
  }

  private val pane = MirrorGeometry.Size(400.0, 800.0)
  private val picture = MirrorGeometry.Size(1440.0, 900.0)
  private val density = 3.0f

  @Test
  fun oneDrawAndOneInvalidatePerDistinctSample() {
    val target = CountingTarget()
    val driver = MirrorTransformDriver(target)
    var zoom = 1.0
    repeat(1_000) {
      zoom += 0.001
      driver.apply(pane, picture, zoom, zoom / 2, 0.0, density)
    }
    assertEquals(1_000, target.draws)
    assertEquals(1_000, target.invalidates)
  }

  @Test
  fun aDuplicateSampleDrawsAndInvalidatesNothing() {
    val target = CountingTarget()
    val driver = MirrorTransformDriver(target)
    driver.apply(pane, picture, 2.0, 10.0, 5.0, density)
    assertEquals(1, target.draws)
    assertEquals(1, target.invalidates)
    repeat(100) { driver.apply(pane, picture, 2.0, 10.0, 5.0, density) }
    assertEquals(1, target.draws)
    assertEquals(1, target.invalidates)
  }

  @Test
  fun losingThePictureIsDrawnAsIdentityOnce() {
    val target = CountingTarget()
    val driver = MirrorTransformDriver(target)
    driver.apply(pane, picture, 1.0, 0.0, 0.0, density)
    driver.apply(pane, null, 1.0, 0.0, 0.0, density)
    assertEquals(2, target.draws)
    assertEquals(2, target.invalidates)
    // The identity is already shown: further samples draw nothing.
    repeat(10) { driver.apply(pane, null, 1.0, 0.0, 0.0, density) }
    assertEquals(2, target.draws)
    assertEquals(2, target.invalidates)
  }
}
