package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The zoom command's frame sequence: enough frames, the exact target at the
 * end, and the anchor's point unmoved in between.
 *
 * [MirrorZoomAnimation] is the real production type the view drives from its
 * Choreographer callback; the view itself is an ExpoView and cannot be
 * instantiated on a plain JVM.
 */
class MirrorZoomAnimationTest {
  private val pane = MirrorGeometry.Size(400.0, 800.0)
  /** Same shape as the pane: fit 0.5, cover 1, so zoom 2 has room on both axes. */
  private val picture = MirrorGeometry.Size(800.0, 1600.0)
  private val fitted = MirrorGeometry.fittedSize(pane, picture)
  private val ceiling = MirrorGeometry.maxZoom(MirrorGeometry.coverZoom(pane, picture))
  private val anchor = MirrorGeometry.Point(100.0, 200.0)

  private fun animation(
    startZoom: Double = MirrorGeometry.MIN_ZOOM,
    startPan: MirrorGeometry.Point = MirrorGeometry.Point.ZERO,
    targetZoom: Double = 2.0,
  ) = MirrorZoomAnimation(pane, picture, ceiling, anchor, startZoom, startPan, targetZoom)

  private fun plan(
    startZoom: Double = MirrorGeometry.MIN_ZOOM,
    startPan: MirrorGeometry.Point = MirrorGeometry.Point.ZERO,
    targetZoom: Double = 2.0,
    animated: Boolean = true,
  ) = MirrorZoomAnimation.plan(
    pane, picture, ceiling, anchor, startZoom, startPan, targetZoom, animated,
  )

  @Test
  fun theMotionSpansAtLeastFourFramesAtSixtyHertz() {
    val animation = animation()
    var frames = 0
    var elapsed = 0L
    while (!animation.isFinished(elapsed)) {
      frames += 1
      elapsed += 16L
    }
    assertTrue("frames at 60 Hz: $frames", frames >= 4)
    assertTrue("finished after ${elapsed}ms", elapsed < 300L)
  }

  @Test
  fun theLastFrameIsExactlyTheUnanimatedTarget() {
    val animation = animation()
    val expected = MirrorGeometry.pinchStep(
      MirrorGeometry.MIN_ZOOM, MirrorGeometry.Point.ZERO, pane, fitted, ceiling,
      from = anchor, to = anchor, factor = 2.0,
    )
    val last = animation.frameAt(MirrorZoomAnimation.DURATION_MS)
    assertEquals(expected.zoom, last.zoom, 0.0)
    assertEquals(expected.pan, last.pan)
    assertEquals(expected.zoom, animation.targetZoom, 0.0)
    assertEquals(expected.pan, animation.targetPan)
  }

  @Test
  fun thePointUnderTheAnchorStaysPut() {
    val animation = animation()
    val before = MirrorGeometry.frameFraction(anchor, pane, picture, 1.0, MirrorGeometry.Point.ZERO)!!
    var elapsed = 16L
    while (!animation.isFinished(elapsed)) {
      val frame = animation.frameAt(elapsed)
      val after = MirrorGeometry.frameFraction(anchor, pane, picture, frame.zoom, frame.pan)!!
      assertEquals("x at ${elapsed}ms", before.x, after.x, 1e-9)
      assertEquals("y at ${elapsed}ms", before.y, after.y, 1e-9)
      elapsed += 16L
    }
  }

  @Test
  fun theStartFrameHoldsTheStart() {
    val animation = animation()
    val first = animation.frameAt(0)
    assertEquals(MirrorGeometry.MIN_ZOOM, first.zoom, 0.0)
    assertEquals(MirrorGeometry.Point.ZERO, first.pan)
    assertFalse(animation.isFinished(0))
  }

  @Test
  fun aStillTargetNeedsNoFrames() {
    val animation = MirrorZoomAnimation(
      pane, picture, ceiling, anchor, 1.5, MirrorGeometry.Point(10.0, 20.0), 1.5,
    )
    assertTrue(animation.isStill)
  }

  @Test
  fun aZoomBackToFitEndsCentred() {
    val animation = MirrorZoomAnimation(
      pane, picture, ceiling, anchor, 2.0, MirrorGeometry.Point(50.0, 100.0), MirrorGeometry.MIN_ZOOM,
    )
    val last = animation.frameAt(MirrorZoomAnimation.DURATION_MS)
    assertEquals(MirrorGeometry.MIN_ZOOM, last.zoom, 0.0)
    assertEquals(MirrorGeometry.Point.ZERO, last.pan)
  }

  @Test
  fun aMissingFlagAnimates() {
    assertTrue(MirrorZoomAnimation.animatedOf(null))
    assertTrue(MirrorZoomAnimation.animatedOf(emptyMap()))
    assertNotNull(plan(animated = MirrorZoomAnimation.animatedOf(null)))
  }

  @Test
  fun anExplicitFalseAppliesOnce() {
    val options = mapOf<String, Any?>("animated" to false)
    assertFalse(MirrorZoomAnimation.animatedOf(options))
    // No frames: the view applies the target in one step.
    assertNull(plan(animated = MirrorZoomAnimation.animatedOf(options)))
    // ...and that one step lands exactly where the last frame would.
    val animation = plan()!!
    val once = MirrorGeometry.pinchStep(
      MirrorGeometry.MIN_ZOOM, MirrorGeometry.Point.ZERO, pane, fitted, ceiling,
      from = anchor, to = anchor, factor = 2.0,
    )
    assertEquals(once.zoom, animation.targetZoom, 0.0)
    assertEquals(once.pan, animation.targetPan)
  }

  @Test
  fun aBaseChangeAppliesOnce() {
    // Leaving Fill for Fit changes the picture slot in the same breath: frames
    // between the bases could be stranded by the resize (Fit stuck at 1.4x).
    assertFalse(MirrorZoomAnimation.animates(animated = true, baseChanged = true))
    // A same-base command, such as Fit while already Fit, still animates.
    assertTrue(MirrorZoomAnimation.animates(animated = true, baseChanged = false))
    assertFalse(MirrorZoomAnimation.animates(animated = false, baseChanged = false))
  }

  @Test
  fun aSecondZoomByDuringTheRunCompoundsTheTarget() {
    val first = plan(targetZoom = 2.0)!!
    val mid = first.frameAt(80L)
    assertTrue("mid-frame zoom ${mid.zoom} is below the target", mid.zoom < first.targetZoom)
    val secondTarget = MirrorZoomAnimation.zoomByTarget(mid.zoom, first.targetZoom, 2.0)
    assertEquals(4.0, secondTarget, 0.0)
    val second = plan(startZoom = mid.zoom, startPan = mid.pan, targetZoom = secondTarget)!!
    assertEquals(4.0, second.frameAt(MirrorZoomAnimation.DURATION_MS).zoom, 0.0)
  }
}
