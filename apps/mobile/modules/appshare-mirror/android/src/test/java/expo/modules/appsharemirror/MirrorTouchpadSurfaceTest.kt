package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * The Flex touchpad surface's mapping: surface dp to frame fractions,
 * isotropic on both axes, and nothing for a surface or point that is not
 * finite.
 */
class MirrorTouchpadSurfaceTest {
  @Test
  fun aFullWidthSwipeIsOneFrameOnBothAxes() {
    val at = MirrorTouchpadSurface.relative(MirrorGeometry.Point(300.0, 300.0), 300.0)
    assertEquals(MirrorGeometry.Point(1.0, 1.0), at)
  }

  @Test
  fun aVerticalStrokeKeepsTheWidthScale() {
    // Half the surface's width down is half a frame, however tall it is.
    val at = MirrorTouchpadSurface.relative(MirrorGeometry.Point(0.0, 150.0), 300.0)
    assertEquals(0.0, at!!.x, 0.0)
    assertEquals(0.5, at.y, 0.0)
  }

  @Test
  fun noWidthOrNoFinitePointMapsNothing() {
    assertNull(MirrorTouchpadSurface.relative(MirrorGeometry.Point(1.0, 1.0), 0.0))
    assertNull(MirrorTouchpadSurface.relative(MirrorGeometry.Point(1.0, 1.0), Double.NaN))
    assertNull(MirrorTouchpadSurface.relative(MirrorGeometry.Point(Double.NaN, 1.0), 300.0))
  }
}
