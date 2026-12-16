package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Kind 9 as the module sends it: the pane is held to the wire range and the
 * wanted rate to 24..120, so a frame-rate preference can never put an
 * invalid fps on the wire.
 */
class MirrorViewportTest {
  private val pane = MirrorGeometry.Size(390.0, 844.0)

  @Test
  fun wantedRateIsClampedToTheWireRange() {
    assertEquals(24, mirrorViewportMessage(pane, true, 0)!!.fps!!)
    assertEquals(24, mirrorViewportMessage(pane, true, 23)!!.fps!!)
    assertEquals(24, mirrorViewportMessage(pane, true, -5)!!.fps!!)
    assertEquals(30, mirrorViewportMessage(pane, true, 30)!!.fps!!)
    assertEquals(60, mirrorViewportMessage(pane, true, 60)!!.fps!!)
    assertEquals(120, mirrorViewportMessage(pane, true, 120)!!.fps!!)
    assertEquals(120, mirrorViewportMessage(pane, true, 121)!!.fps!!)
  }

  @Test
  fun theLocalCursorFlagTravelsAsGiven() {
    assertEquals(true, mirrorViewportMessage(pane, true, 60)!!.localCursor)
    assertEquals(false, mirrorViewportMessage(pane, false, 60)!!.localCursor)
  }

  @Test
  fun autoTravelsAsAFlagAndKeepsItsNumber() {
    // Auto is not "no rate": the display's number still travels for display
    // and stays clamped like a manual ceiling.
    val auto = mirrorViewportMessage(pane, true, 60, autoFPS = true)!!
    assertTrue(auto.autoFPS)
    assertEquals(60, auto.fps!!)
    assertEquals(120, mirrorViewportMessage(pane, true, 500, autoFPS = true)!!.fps!!)
    assertTrue(mirrorViewportMessage(pane, true, 0, autoFPS = true)!!.autoFPS)
    assertEquals(24, mirrorViewportMessage(pane, true, 0, autoFPS = true)!!.fps!!)

    // Manual is the omission, including at the same number.
    assertFalse(mirrorViewportMessage(pane, true, 60)!!.autoFPS)
    assertTrue(
      "the same rate in Auto and manual is still two messages",
      mirrorViewportMessage(pane, true, 60, autoFPS = true) !=
        mirrorViewportMessage(pane, true, 60),
    )
  }

  @Test
  fun paneSizeIsClampedToTheWireRange() {
    val tiny = mirrorViewportMessage(MirrorGeometry.Size(0.5, 0.25), true, 60)!!
    assertEquals(1.0, tiny.width, 0.0)
    assertEquals(1.0, tiny.height, 0.0)

    val huge = mirrorViewportMessage(MirrorGeometry.Size(20_000.0, 30_000.0), true, 60)!!
    assertEquals(16384.0, huge.width, 0.0)
    assertEquals(16384.0, huge.height, 0.0)

    val exact = mirrorViewportMessage(MirrorGeometry.Size(390.5, 844.25), true, 60)!!
    assertEquals(390.5, exact.width, 0.0)
    assertEquals(844.25, exact.height, 0.0)
  }

  @Test
  fun aPaneWithNoSizeIsNotSent() {
    for (size in
      listOf(
        MirrorGeometry.Size(0.0, 844.0),
        MirrorGeometry.Size(390.0, 0.0),
        MirrorGeometry.Size(-1.0, 844.0),
        MirrorGeometry.Size(Double.NaN, 844.0),
        MirrorGeometry.Size(390.0, Double.POSITIVE_INFINITY),
      )) {
      assertNull(mirrorViewportMessage(size, true, 60))
    }
  }
}
