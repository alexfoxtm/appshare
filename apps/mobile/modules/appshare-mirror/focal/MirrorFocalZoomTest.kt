package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs
import kotlin.math.max

/**
 * Pure-JVM tests for [MirrorFocalZoom]. No view, no device, no network:
 * compiled with the cached Kotlin compiler and run against cached JUnit.
 *
 * Covers the Zoom Spec math-lane contract: focal invariance on random
 * sequences, exact composition to one baseline step, continuous clamp
 * transitions, inverse round-trips, base-scale changes preserving the
 * gesture zoom (fit/fill is only the base scale input), and fold/resize
 * keeping the logical zoom.
 */
class MirrorFocalZoomTest {
  private val view = MirrorFocalZoom.Size(400.0, 800.0)
  private val content = MirrorFocalZoom.Size(1440.0, 900.0)

  /** Fit base: min(400/1440, 800/900). */
  private val fitBase = minOf(view.width / content.width, view.height / content.height)
  /** Fill base: max(400/1440, 800/900). */
  private val fillBase = maxOf(view.width / content.width, view.height / content.height)
  private val cover = fillBase / fitBase
  private val ceiling = cover * 5.0

  private fun ctx(base: Double = fitBase): MirrorFocalZoom.Context =
    MirrorFocalZoom.Context(view = view, content = content, baseScale = base, maxScale = ceiling)

  /** Deterministic generator: the suite reproduces run to run. */
  private class Lcg(seed: Long) {
    private var state = seed
    fun next(): Double {
      state = state * 6364136223846793005L + 1442695040888963407L
      return ((state ushr 11).toDouble()) / (1L shl 53).toDouble()
    }
    fun range(lo: Double, hi: Double): Double = lo + next() * (hi - lo)
  }

  private fun unclamped(state: MirrorFocalZoom.State, c: MirrorFocalZoom.Context): Boolean {
    if (state.gestureZoom <= c.minScale + 1e-9 || state.gestureZoom >= c.maxScale - 1e-9) return false
    val limits = MirrorFocalZoom.panLimits(c.view, c.content, c.baseScale, state.gestureZoom)
    return abs(state.offset.x) < limits.x - 1e-9 && abs(state.offset.y) < limits.y - 1e-9
  }

  @Test
  fun focalPointStaysFixedOnRandomSequences() {
    val c = ctx()
    val random = Lcg(20261214L)
    var compared = 0
    repeat(40) {
      var state = MirrorFocalZoom.State(
        random.range(1.2, 5.0),
        MirrorFocalZoom.Point(random.range(-40.0, 40.0), random.range(-120.0, 120.0)),
      )
      // Re-clamp the random start so the first comparison is meaningful.
      state = MirrorFocalZoom.withViewSize(state, c, view)
      var focal = MirrorFocalZoom.Point(random.range(60.0, 340.0), random.range(100.0, 700.0))
      repeat(60) { step ->
        val factor = 1.0 + (random.next() - 0.5) * 0.16
        val pan = MirrorFocalZoom.Point(random.range(-15.0, 15.0), random.range(-15.0, 15.0))
        val before = MirrorFocalZoom.inverse(focal, state, c)
        val after = MirrorFocalZoom.step(state, focal, factor, pan, c)
        val to = MirrorFocalZoom.Point(focal.x + pan.x, focal.y + pan.y)
        if (before != null && unclamped(state, c) && unclamped(after, c)) {
          // The scale turns around the focal point and the pan shifts it:
          // the source point under the focal point lands on focal + pan.
          val held = MirrorFocalZoom.inverse(to, after, c)
          assertNotNull("step $step: degenerate inverse", held)
          assertEquals("step $step x", before.x, held!!.x, 1e-9)
          assertEquals("step $step y", before.y, held.y, 1e-9)
          compared += 1
        }
        state = after
        focal = to
      }
      assertTrue("zoom stays in range", state.gestureZoom in c.minScale..c.maxScale)
      val limits = MirrorFocalZoom.panLimits(c.view, c.content, c.baseScale, state.gestureZoom)
      assertTrue("pan x stays in its limit", abs(state.offset.x) <= limits.x + 1e-9)
      assertTrue("pan y stays in its limit", abs(state.offset.y) <= limits.y + 1e-9)
    }
    assertTrue("most steps must compare unclamped, got $compared", compared >= 500)
  }

  @Test
  fun pureScaleLeavesTheFocalPointFixed() {
    val c = ctx()
    val random = Lcg(77L)
    repeat(100) {
      val state = MirrorFocalZoom.State(
        random.range(1.1, 10.0),
        MirrorFocalZoom.Point(random.range(-100.0, 100.0), random.range(-300.0, 300.0)),
      )
      val clamped = MirrorFocalZoom.withViewSize(state, c, view)
      val focal = MirrorFocalZoom.Point(random.range(0.0, 400.0), random.range(0.0, 800.0))
      val factor = random.range(0.5, 1.8)
      val before = MirrorFocalZoom.inverse(focal, clamped, c)
      val after = MirrorFocalZoom.step(clamped, focal, factor, MirrorFocalZoom.Point(0.0, 0.0), c)
      if (before != null && unclamped(clamped, c) && unclamped(after, c)) {
        val held = MirrorFocalZoom.inverse(focal, after, c)
        assertNotNull(held)
        assertEquals(before.x, held!!.x, 1e-9)
        assertEquals(before.y, held.y, 1e-9)
      }
    }
  }

  @Test
  fun successiveStepsComposeToOneBaselineStep() {
    // Square content: both pan limits grow with the zoom, so random walks
    // stay unclamped and the composition is exercised, not skipped.
    val square = MirrorFocalZoom.Size(400.0, 800.0)
    val base = minOf(view.width / square.width, view.height / square.height)
    val squareCtx = MirrorFocalZoom.Context(view = view, content = square, baseScale = base, maxScale = ceiling)
    var compared = 0
    val random = Lcg(4242L)
    val c = squareCtx
    repeat(40) { trial ->
      val start = MirrorFocalZoom.State(
        random.range(2.5, 4.5),
        MirrorFocalZoom.Point(random.range(-30.0, 30.0), random.range(-100.0, 100.0)),
      )
      val first = MirrorFocalZoom.Point(random.range(80.0, 320.0), random.range(150.0, 650.0))
      val count = 2 + (random.next() * 7).toInt()
      var sequential = start
      var focal = first
      var totalFactor = 1.0
      var totalPan = MirrorFocalZoom.Point(0.0, 0.0)
      var clamped = !unclamped(start, c)
      repeat(count) {
        val factor = 1.0 + (random.next() - 0.5) * 0.08
        val pan = MirrorFocalZoom.Point(random.range(-6.0, 6.0), random.range(-6.0, 6.0))
        sequential = MirrorFocalZoom.step(sequential, focal, factor, pan, c)
        if (!unclamped(sequential, c)) clamped = true
        totalFactor *= factor
        totalPan = MirrorFocalZoom.Point(totalPan.x + pan.x, totalPan.y + pan.y)
        focal = MirrorFocalZoom.Point(focal.x + pan.x, focal.y + pan.y)
      }
      if (clamped) return@repeat // clamping is path-dependent by design; covered elsewhere
      assertTrue("trial $trial must stay unclamped", unclamped(sequential, c))
      val baseline = MirrorFocalZoom.step(start, first, totalFactor, totalPan, c)
      assertEquals("trial $trial zoom", baseline.gestureZoom, sequential.gestureZoom, 1e-9)
      assertEquals("trial $trial pan x", baseline.offset.x, sequential.offset.x, 1e-9)
      assertEquals("trial $trial pan y", baseline.offset.y, sequential.offset.y, 1e-9)
      compared += 1
    }
    assertTrue("most trials must compare, got $compared", compared >= 20)
  }

  @Test
  fun clampTransitionsAreContinuous() {
    val c = ctx()
    val focal = MirrorFocalZoom.Point(300.0, 600.0)
    val zero = MirrorFocalZoom.Point(0.0, 0.0)
    val start = MirrorFocalZoom.State(8.0, MirrorFocalZoom.Point(10.0, -40.0))

    // Sweep the factor through the ceiling in 1% steps from the baseline.
    var previous = MirrorFocalZoom.step(start, focal, 1.0, zero, c)
    for (i in 1..200) {
      val factor = 1.0 + i * 0.01
      val next = MirrorFocalZoom.step(start, focal, factor, zero, c)
      val expected = minOf(8.0 * factor, ceiling)
      assertEquals("sweep $i zoom", expected, next.gestureZoom, 1e-12)
      // Continuous: one 1% input step moves the zoom by at most 1% of 8.
      assertTrue("sweep $i zoom jump", abs(next.gestureZoom - previous.gestureZoom) <= 0.08 + 1e-9)
      // The pan rides the effective (post-clamp) ratio, so it is continuous too:
      // one 1% input step moves each axis by at most 1% of its focal arm.
      val armX = abs(focal.x - 200.0 - start.offset.x)
      val armY = abs(focal.y - 400.0 - start.offset.y)
      assertTrue("sweep $i pan jump", abs(next.offset.x - previous.offset.x) <= armX * 0.01 + 1e-6)
      assertTrue("sweep $i pan y jump", abs(next.offset.y - previous.offset.y) <= armY * 0.01 + 1e-6)
      previous = next
    }

    // At the ceiling, spreading further changes nothing.
    val top = MirrorFocalZoom.step(start, focal, 4.0, zero, c)
    assertEquals(ceiling, top.gestureZoom, 1e-12)
    val held = MirrorFocalZoom.step(top, focal, 2.0, zero, c)
    assertEquals(top.gestureZoom, held.gestureZoom, 0.0)
    assertEquals(top.offset.x, held.offset.x, 0.0)
    assertEquals(top.offset.y, held.offset.y, 0.0)

    // Reversing leaves the ceiling at once: no stick, no hysteresis.
    val reversed = MirrorFocalZoom.step(top, focal, 0.5, zero, c)
    assertEquals(ceiling * 0.5, reversed.gestureZoom, 1e-12)

    // The floor mirrors the ceiling.
    val low = MirrorFocalZoom.State(1.5, MirrorFocalZoom.Point(0.0, 0.0))
    val floored = MirrorFocalZoom.step(low, focal, 0.1, zero, c)
    assertEquals(c.minScale, floored.gestureZoom, 1e-12)
    assertEquals(0.0, floored.offset.x, 0.0)
    assertEquals(0.0, floored.offset.y, 0.0)
    val lifted = MirrorFocalZoom.step(floored, focal, 2.0, zero, c)
    assertEquals(2.0, lifted.gestureZoom, 1e-12)
  }

  @Test
  fun inverseRoundTripsPointsWithinTolerance() {
    val c = ctx()
    val states = listOf(
      MirrorFocalZoom.initial(),
      MirrorFocalZoom.State(2.5, MirrorFocalZoom.Point(30.0, -80.0)),
      MirrorFocalZoom.State(ceiling, MirrorFocalZoom.Point(0.0, 200.0)),
    )
    val viewXs = listOf(-50.0, 0.0, 137.0, 400.0, 450.0)
    val viewYs = listOf(-50.0, 0.0, 513.0, 800.0, 850.0)
    for ((si, state) in states.withIndex()) {
      val clamped = MirrorFocalZoom.withViewSize(state, c, view)
      for (x in viewXs) for (y in viewYs) {
        val viewPoint = MirrorFocalZoom.Point(x, y)
        val fraction = MirrorFocalZoom.inverse(viewPoint, clamped, c)
        assertNotNull("state $si view ($x, $y)", fraction)
        val back = MirrorFocalZoom.forward(fraction!!, clamped, c)
        assertNotNull(back)
        assertEquals("state $si round-trip x ($x, $y)", x, back!!.x, 1e-9)
        assertEquals("state $si round-trip y ($x, $y)", y, back.y, 1e-9)
      }
      for (fx in listOf(-0.2, 0.0, 0.25, 0.5, 0.75, 1.0, 1.2)) {
        for (fy in listOf(-0.2, 0.0, 0.25, 0.5, 0.75, 1.0, 1.2)) {
          val fraction = MirrorFocalZoom.Point(fx, fy)
          val viewPoint = MirrorFocalZoom.forward(fraction, clamped, c)
          assertNotNull("state $si forward ($fx, $fy)", viewPoint)
          val back = MirrorFocalZoom.inverse(viewPoint!!, clamped, c)
          assertNotNull(back)
          assertEquals("state $si fraction x ($fx, $fy)", fx, back!!.x, 1e-12)
          assertEquals("state $si fraction y ($fx, $fy)", fy, back.y, 1e-12)
        }
      }
    }
  }

  @Test
  fun baseScaleChangePreservesGestureZoom() {
    val fit = ctx(fitBase)
    val fill = ctx(fillBase)
    val random = Lcg(9001L)
    repeat(25) { trial ->
      var state = MirrorFocalZoom.initial()
      var focal = MirrorFocalZoom.Point(200.0, 400.0)
      repeat(10) {
        val factor = 1.0 + (random.next() - 0.5) * 0.2
        val pan = MirrorFocalZoom.Point(random.range(-10.0, 10.0), random.range(-10.0, 10.0))
        state = MirrorFocalZoom.step(state, focal, factor, pan, fit)
        focal = MirrorFocalZoom.Point(focal.x + pan.x, focal.y + pan.y)
      }
      // Fit -> fill is only a base-scale input: the gesture zoom is kept exactly.
      val moved = MirrorFocalZoom.withBaseScale(state, fit, fillBase)
      assertEquals("trial $trial zoom", state.gestureZoom, moved.gestureZoom, 0.0)
      val limits = MirrorFocalZoom.panLimits(fill.view, fill.content, fillBase, moved.gestureZoom)
      assertTrue("trial $trial pan x", abs(moved.offset.x) <= limits.x + 1e-9)
      assertTrue("trial $trial pan y", abs(moved.offset.y) <= limits.y + 1e-9)
      // The centre fraction still sits on the centre plus the kept pan.
      val centre = MirrorFocalZoom.forward(MirrorFocalZoom.Point(0.5, 0.5), moved, fill)
      assertNotNull(centre)
      assertEquals(400.0 / 2 + moved.offset.x, centre!!.x, 1e-9)
      assertEquals(800.0 / 2 + moved.offset.y, centre.y, 1e-9)
      // Round-trips still hold under the new base.
      val probe = MirrorFocalZoom.Point(123.0, 456.0)
      val back = MirrorFocalZoom.forward(MirrorFocalZoom.inverse(probe, moved, fill)!!, moved, fill)
      assertNotNull(back)
      assertEquals(probe.x, back!!.x, 1e-9)
      assertEquals(probe.y, back.y, 1e-9)
    }
  }

  @Test
  fun sameGestureReachesSameZoomUnderFitAndFill() {
    // The gesture never toggles the base: one factor/pan script yields the
    // identical gesture-zoom trajectory under fit and under fill.
    val fit = ctx(fitBase)
    val fill = ctx(fillBase)
    val random = Lcg(31337L)
    var fitState = MirrorFocalZoom.initial()
    var fillState = MirrorFocalZoom.initial()
    var focal = MirrorFocalZoom.Point(200.0, 400.0)
    repeat(30) { step ->
      val factor = 1.0 + (random.next() - 0.5) * 0.12
      val pan = MirrorFocalZoom.Point(random.range(-8.0, 8.0), random.range(-8.0, 8.0))
      fitState = MirrorFocalZoom.step(fitState, focal, factor, pan, fit)
      fillState = MirrorFocalZoom.step(fillState, focal, factor, pan, fill)
      assertEquals("step $step zoom", fitState.gestureZoom, fillState.gestureZoom, 0.0)
      focal = MirrorFocalZoom.Point(focal.x + pan.x, focal.y + pan.y)
    }
  }

  @Test
  fun resizeKeepsTheLogicalZoom() {
    val c = ctx()
    val random = Lcg(555L)
    val folded = MirrorFocalZoom.Size(800.0, 400.0)
    repeat(25) { trial ->
      var state = MirrorFocalZoom.initial()
      var focal = MirrorFocalZoom.Point(200.0, 400.0)
      repeat(8) {
        val factor = 1.0 + (random.next() - 0.5) * 0.2
        val pan = MirrorFocalZoom.Point(random.range(-10.0, 10.0), random.range(-10.0, 10.0))
        state = MirrorFocalZoom.step(state, focal, factor, pan, c)
        focal = MirrorFocalZoom.Point(focal.x + pan.x, focal.y + pan.y)
      }
      // A fold/resize re-derives the transform: same logical zoom and pan,
      // re-clamped only where the new limits are tighter.
      val resized = MirrorFocalZoom.withViewSize(state, c, folded)
      assertEquals("trial $trial zoom", state.gestureZoom, resized.gestureZoom, 0.0)
      val foldedCtx = MirrorFocalZoom.Context(
        view = folded, content = content, baseScale = fitBase, maxScale = ceiling,
      )
      val limits = MirrorFocalZoom.panLimits(folded, content, fitBase, resized.gestureZoom)
      assertTrue("trial $trial pan x", abs(resized.offset.x) <= limits.x + 1e-9)
      assertTrue("trial $trial pan y", abs(resized.offset.y) <= limits.y + 1e-9)
      // The centre fraction sits on the new centre plus the kept pan.
      val centre = MirrorFocalZoom.forward(MirrorFocalZoom.Point(0.5, 0.5), resized, foldedCtx)
      assertNotNull(centre)
      assertEquals(folded.width / 2 + resized.offset.x, centre!!.x, 1e-9)
      assertEquals(folded.height / 2 + resized.offset.y, centre.y, 1e-9)
      // Round-trips still hold under the new view size.
      val probe = MirrorFocalZoom.Point(600.0, 123.0)
      val back = MirrorFocalZoom.forward(MirrorFocalZoom.inverse(probe, resized, foldedCtx)!!, resized, foldedCtx)
      assertNotNull(back)
      assertEquals(probe.x, back!!.x, 1e-9)
      assertEquals(probe.y, back.y, 1e-9)
    }
  }

  @Test
  fun degenerateInputsStayTotal() {
    val c = ctx()
    val state = MirrorFocalZoom.State(2.0, MirrorFocalZoom.Point(20.0, -30.0))
    val focal = MirrorFocalZoom.Point(200.0, 400.0)
    val pan = MirrorFocalZoom.Point(5.0, -7.0)
    // A broken factor keeps the zoom but still applies the pan.
    for (bad in listOf(0.0, -1.5, Double.NaN, Double.POSITIVE_INFINITY)) {
      val next = MirrorFocalZoom.step(state, focal, bad, pan, c)
      assertEquals("factor $bad zoom", state.gestureZoom, next.gestureZoom, 0.0)
      assertTrue("factor $bad finite", next.offset.x.isFinite() && next.offset.y.isFinite())
    }
    // Zero/degenerate content: no mapping, centred pan.
    val empty = MirrorFocalZoom.Context(
      view = view, content = MirrorFocalZoom.Size(0.0, 900.0), baseScale = fitBase, maxScale = ceiling,
    )
    assertNull(MirrorFocalZoom.inverse(focal, state, empty))
    assertNull(MirrorFocalZoom.forward(MirrorFocalZoom.Point(0.5, 0.5), state, empty))
    val limits = MirrorFocalZoom.panLimits(empty.view, empty.content, empty.baseScale, 3.0)
    assertEquals(0.0, limits.x, 0.0)
    // A NaN zoom sanitises to the floor instead of poisoning the state.
    val poisoned = MirrorFocalZoom.step(
      MirrorFocalZoom.State(Double.NaN, MirrorFocalZoom.Point(1.0, 2.0)),
      focal, 1.5, MirrorFocalZoom.Point(0.0, 0.0), c,
    )
    assertEquals(c.minScale * 1.5, poisoned.gestureZoom, 1e-12)
    assertTrue(poisoned.offset.x.isFinite() && poisoned.offset.y.isFinite())
  }
}
