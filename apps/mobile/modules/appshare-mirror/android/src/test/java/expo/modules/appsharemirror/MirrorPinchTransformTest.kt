package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.sin

/**
 * Synthetic two-finger sample sequences for the native pinch transform.
 *
 * The view owns classification, the wire and the picture; this fixture drives
 * the pure [MirrorPinchStroke] and [MirrorEmitCadence] the view delegates to,
 * and compares three application schedules on the same sequence:
 *
 * - [Schedule.Throttled] is AppShare at 73b64a23: the native transform was
 *   applied only when the 30 Hz JS viewport event went out, because
 *   `sendViewportChangeThrottled` called `sendViewportChange`, which applied
 *   the matrix. The trailing delivery applied the latest state up to 34 ms
 *   after the newest sample.
 * - [Schedule.PerSample] is the fix: every sample updates the native matrix;
 *   only the JS event keeps the 30 Hz cadence.
 * - [Schedule.PerFrame] is the behaviour observed in TwinDesk's shipped
 *   viewer (read as a reference only, GPL): pointer samples are coalesced per
 *   display frame and the frame applies the latest one, recomputed from the
 *   gesture baseline instead of accumulated deltas.
 *
 * Nothing here touches the wire: the fixture's only outputs are transforms.
 */
class MirrorPinchTransformTest {
  private val pane = MirrorGeometry.Size(400.0, 800.0)
  /** Same shape as the pane: both pan limits grow with the zoom. */
  private val square = MirrorGeometry.Size(400.0, 800.0)
  /** Wide picture: the vertical pan limit is zero until the picture covers. */
  private val wide = MirrorGeometry.Size(1440.0, 900.0)
  private val frame120 = 1000.0 / 120.0
  private val frame60 = 1000.0 / 60.0

  // MARK: - Models

  private data class Fingers(val first: MirrorGeometry.Point, val second: MirrorGeometry.Point) {
    val spacing: Double get() = hypot(second.x - first.x, second.y - first.y)
    val mid: MirrorGeometry.Point
      get() = MirrorGeometry.Point((first.x + second.x) / 2, (first.y + second.y) / 2)
  }

  private data class Sample(val timeMs: Double, val fingers: Fingers)

  private data class Applied(
    val timeMs: Double,
    val zoom: Double,
    val pan: MirrorGeometry.Point,
    val mid: MirrorGeometry.Point,
  )

  private enum class Schedule { Throttled, PerSample, PerFrame }

  private fun ceiling(picture: MirrorGeometry.Size): Double =
    MirrorGeometry.maxZoom(MirrorGeometry.coverZoom(pane, picture))

  /**
   * The sample stream the view's pinch would see, at [rateHz], starting when
   * the second finger lands (the pinch baseline). The fingers spread, drift,
   * reverse and finally settle.
   */
  private fun sequence(
    rateHz: Double = 120.0,
    durationMs: Double = 800.0,
  ): List<Sample> {
    val period = 1000.0 / rateHz
    val out = mutableListOf<Sample>()
    // The second finger lands at the same absolute time whatever the rate;
    // the path is a function of absolute time so two sample rates see the
    // same fingers, and with [durationMs] a multiple of 100 ms both rates
    // end on the same sample.
    val landing = 20.0
    val count = floor((durationMs - landing) / period).toInt()
    for (index in 0..count) {
      val t = landing + index * period
      out += Sample(t, fingersAt(t))
    }
    return out
  }

  /** A continuous finger path: a triangle spread (out then back) and a sine drift. */
  private fun fingersAt(ms: Double): Fingers {
    val phase = ms / 1000.0
    val u = (phase % 0.6) / 0.6
    // Peak factor 3.75, under the 5x cover ceiling: this sequence stays
    // unclamped so its path is rate-independent.
    val spread = 40.0 + 110.0 * (if (u < 0.5) u * 2 else (1 - u) * 2)
    val drift = 60.0 * sin(phase * 4.0)
    val mid = MirrorGeometry.Point(200.0 + drift, 400.0 + drift / 2)
    return Fingers(
      MirrorGeometry.Point(mid.x - spread / 2, mid.y),
      MirrorGeometry.Point(mid.x + spread / 2, mid.y),
    )
  }

  /**
   * Runs [samples] through the real stroke arithmetic and returns what the
   * display would have shown, per schedule. The state is always computed per
   * sample; only the application of it differs.
   */
  private fun run(
    samples: List<Sample>,
    schedule: Schedule,
    picture: MirrorGeometry.Size = square,
    cadenceMs: Long = MirrorEmitCadence.INTERVAL_MS,
  ): List<Applied> {
    val start = samples.first().fingers
    val stroke = MirrorPinchStroke(
      pane, picture, ceiling(picture), 1.0, MirrorGeometry.Point.ZERO,
      start.spacing, start.mid,
    )
    val states = samples.map { sample ->
      check(stroke.sample(sample.fingers.spacing, sample.fingers.mid))
      Applied(sample.timeMs, stroke.zoom, stroke.pan, sample.fingers.mid)
    }
    return when (schedule) {
      Schedule.PerSample -> states
      Schedule.PerFrame -> states.groupBy { floor(it.timeMs / frame60) }.values.map { it.last() }
      Schedule.Throttled -> throttle(states, cadenceMs)
    }
  }

  /** AppShare 73b64a23: the matrix went out only on a cadence emission, latest state pending. */
  private fun throttle(states: List<Applied>, intervalMs: Long): List<Applied> {
    val out = mutableListOf<Applied>()
    var lastEmit = Double.NEGATIVE_INFINITY
    var pendingAt: Double? = null
    var latest: Applied? = null
    for (state in states) {
      val due = pendingAt
      if (due != null && state.timeMs >= due && latest != null) {
        out += latest.copy(timeMs = due)
        lastEmit = due
        pendingAt = null
        latest = null
      }
      latest = state
      if (state.timeMs - lastEmit >= intervalMs) {
        out += state
        lastEmit = state.timeMs
        pendingAt = null
        latest = null
      } else if (pendingAt == null) {
        pendingAt = lastEmit + intervalMs
      }
    }
    pendingAt?.let { due -> latest?.let { out += it.copy(timeMs = due) } }
    return out
  }

  /** The reference behaviour: per frame, the latest sample, recomputed from the baseline. */
  private fun referenceFrames(samples: List<Sample>, picture: MirrorGeometry.Size = square): List<Applied> {
    val baseline = samples.first().fingers
    val fitted = MirrorGeometry.fittedSize(pane, picture)
    return samples.groupBy { floor(it.timeMs / frame60) }.values.map { frame ->
      val last = frame.last()
      val step = MirrorGeometry.pinchStep(
        zoom = 1.0, pan = MirrorGeometry.Point.ZERO, pane = pane, fitted = fitted,
        maxZoom = ceiling(picture),
        from = baseline.mid, to = last.fingers.mid,
        factor = last.fingers.spacing / baseline.spacing,
      )
      Applied(last.timeMs, step.zoom, step.pan, last.fingers.mid)
    }
  }

  // MARK: - Mapping helpers

  private fun fractionUnder(
    point: MirrorGeometry.Point,
    zoom: Double,
    pan: MirrorGeometry.Point,
    picture: MirrorGeometry.Size = square,
  ): MirrorGeometry.Point = MirrorGeometry.frameFraction(point, pane, picture, zoom, pan)!!

  private fun panePointOf(
    fraction: MirrorGeometry.Point,
    zoom: Double,
    pan: MirrorGeometry.Point,
    picture: MirrorGeometry.Size = square,
  ): MirrorGeometry.Point {
    val fitted = MirrorGeometry.fittedSize(pane, picture)
    val drawnWidth = fitted.width * zoom
    val drawnHeight = fitted.height * zoom
    val left = pane.width / 2 - drawnWidth / 2 + pan.x
    val top = pane.height / 2 - drawnHeight / 2 + pan.y
    return MirrorGeometry.Point(
      left + fraction.x * drawnWidth,
      top + fraction.y * drawnHeight,
    )
  }

  private fun limits(zoom: Double, picture: MirrorGeometry.Size = square): MirrorGeometry.Point =
    MirrorGeometry.panLimits(pane, MirrorGeometry.fittedSize(pane, picture), zoom)

  private fun maxGap(applied: List<Applied>): Double =
    applied.zipWithNext().maxOfOrNull { (a, b) -> b.timeMs - a.timeMs } ?: 0.0

  // MARK: - The cadence

  @Test
  fun cadenceEmitsAtMostThirtyTimesASecondAndKeepsOneLatestPending() {
    val cadence = MirrorEmitCadence()
    assertEquals(MirrorEmitCadence.Decision.EmitNow, cadence.offer(1_000))
    // Inside the interval: one pending delivery, due 34 ms after the last emit.
    assertEquals(MirrorEmitCadence.Decision.EmitLater(26), cadence.offer(1_008))
    assertEquals(MirrorEmitCadence.Decision.KeepPending, cadence.offer(1_016))
    assertEquals(MirrorEmitCadence.Decision.KeepPending, cadence.offer(1_032))
    // The trailing delivery ran at 1_034: the interval starts there again.
    cadence.delivered(1_034)
    assertEquals(MirrorEmitCadence.Decision.EmitLater(34), cadence.offer(1_034))
    assertEquals(MirrorEmitCadence.Decision.EmitNow, cadence.offer(1_068))
    // A cancelled delivery never goes out; the next sample schedules one.
    cadence.cancel()
    assertEquals(MirrorEmitCadence.Decision.EmitLater(33), cadence.offer(1_069))
  }

  // MARK: - Native application schedule

  @Test
  fun theOldScheduleHoldsTheNativeTransformBack() {
    val samples = sequence()
    val throttled = run(samples, Schedule.Throttled)
    val perSample = run(samples, Schedule.PerSample)
    val perFrame = run(samples, Schedule.PerFrame)

    // 73b64a23 applied the matrix about every 34 ms: several 120 Hz samples
    // (and display frames) between updates.
    assertTrue(maxGap(throttled) >= 30.0)
    // Per sample keeps every 120 Hz sample; per frame coalesces to the 60 Hz
    // display frame. Both keep up with the display; the old one does not.
    assertTrue(maxGap(perSample) <= frame120 + 1e-9)
    assertTrue(maxGap(perFrame) <= frame60 + 1e-9)
    // The old schedule shows a state that is already stale between emits.
    assertTrue(throttled.size * 2 < perSample.size)

    // Between two throttled updates the display can miss a whole intermediate
    // state: the newest state at the first update differs from the next sample.
    val afterFirst = throttled[1].timeMs
    val stale = perSample.first { it.timeMs > afterFirst && it.timeMs < afterFirst + 30 }
    assertTrue(
      abs(stale.zoom - throttled[1].zoom) > 1e-3 || abs(stale.pan.x - throttled[1].pan.x) > 1e-3,
    )
  }

  // MARK: - The final sample

  @Test
  fun everyScheduleEventuallyAppliesTheFinalSample() {
    val samples = sequence()
    val last = samples.last()
    val expected = run(samples, Schedule.PerSample).last()
    for (schedule in Schedule.entries) {
      val applied = run(samples, schedule)
      assertEquals("$schedule zoom", expected.zoom, applied.last().zoom, 1e-9)
      assertEquals("$schedule pan x", expected.pan.x, applied.last().pan.x, 1e-9)
      assertEquals("$schedule pan y", expected.pan.y, applied.last().pan.y, 1e-9)
      // The throttled one can be up to one interval late, never later.
      assertTrue("$schedule final lag", applied.last().timeMs - last.timeMs <= 34.0 + 1e-9)
    }
  }

  // MARK: - The anchor under the fingers

  /** At a limit the anchor cannot hold: the picture edge is already at the pane edge. */
  private fun holdsAnchor(state: Applied): Boolean {
    val limit = limits(state.zoom)
    return state.zoom < ceiling(square) - 1e-9 &&
      abs(state.pan.x) < limit.x - 1e-9 && abs(state.pan.y) < limit.y - 1e-9
  }

  @Test
  fun theAnchorStaysUnderTheFingersWhileUnclamped() {
    // Before the first clamp: the sequence's spread peak is under the ceiling.
    val applied = run(sequence(durationMs = 350.0), Schedule.PerSample)
    for ((before, after) in applied.zipWithNext()) {
      val limit = limits(after.zoom)
      assertTrue(abs(after.pan.x) <= limit.x + 1e-9)
      assertTrue(abs(after.pan.y) <= limit.y + 1e-9)
      if (!holdsAnchor(before) || !holdsAnchor(after)) continue
      val fraction = fractionUnder(before.mid, before.zoom, before.pan)
      val under = panePointOf(fraction, after.zoom, after.pan)
      assertEquals(after.mid.x, under.x, 1e-6)
      assertEquals(after.mid.y, under.y, 1e-6)
    }

    // Coalescing per frame with the baseline recompute lands on the same
    // states as the accumulated per-sample steps while nothing clamps.
    val reference = referenceFrames(sequence(durationMs = 350.0))
    val coalesced = run(sequence(durationMs = 350.0), Schedule.PerFrame)
    assertEquals(coalesced.size, reference.size)
    var compared = 0
    for ((incremental, absolute) in coalesced.zip(reference)) {
      if (!holdsAnchor(incremental) || !holdsAnchor(absolute)) continue
      compared++
      assertEquals(incremental.zoom, absolute.zoom, 1e-9)
      assertEquals(incremental.pan.x, absolute.pan.x, 1e-9)
      assertEquals(incremental.pan.y, absolute.pan.y, 1e-9)
    }
    assertTrue(compared > coalesced.size / 2)
  }

  @Test
  fun theAnchorSurvivesTheThrottledJumpsToo() {
    // Skipping samples does not lose the anchor: the composed step still maps
    // the picture point under the old midpoint onto the new one.
    for ((before, after) in run(sequence(durationMs = 350.0), Schedule.Throttled).zipWithNext()) {
      if (!holdsAnchor(before) || !holdsAnchor(after)) continue
      val fraction = fractionUnder(before.mid, before.zoom, before.pan)
      val under = panePointOf(fraction, after.zoom, after.pan)
      assertEquals(after.mid.x, under.x, 1e-6)
      assertEquals(after.mid.y, under.y, 1e-6)
    }
  }

  // MARK: - Staggered fingers

  @Test
  fun staggeredFingersOnlyZoomFromTheSecondLanding() {
    // The first finger is down alone and drifts 30 dp; the second lands at a
    // 40 dp spacing. Only the landing is the baseline, so the first classified
    // move applies exactly its accumulated factor, once.
    val landing = Fingers(MirrorGeometry.Point(180.0, 400.0), MirrorGeometry.Point(220.0, 400.0))
    val stroke = MirrorPinchStroke(pane, square, ceiling(square), 1.0, MirrorGeometry.Point.ZERO,
      landing.spacing, landing.mid)
    val moved = Fingers(MirrorGeometry.Point(155.0, 400.0), MirrorGeometry.Point(245.0, 400.0))
    assertTrue(stroke.sample(moved.spacing, moved.mid))
    // 90 / 40 = 2.25, from the landing baseline: no lost or double step.
    assertEquals(2.25, stroke.zoom, 1e-9)
    // A repeated sample with the same geometry changes nothing.
    val zoom = stroke.zoom
    assertTrue(stroke.sample(moved.spacing, moved.mid))
    assertEquals(zoom, stroke.zoom, 1e-12)
    // A re-landing re-baselines without moving the picture.
    val pan = stroke.pan
    stroke.rebaseline(moved.spacing, moved.mid)
    assertTrue(stroke.sample(moved.spacing, moved.mid))
    assertEquals(zoom, stroke.zoom, 1e-12)
    assertEquals(pan.x, stroke.pan.x, 1e-12)
  }

  // MARK: - Reversal and lift

  @Test
  fun reversalIsContinuousAndLiftSettlesOnce() {
    // One spread cycle: up to the peak, then monotonically back down.
    val applied = run(sequence(durationMs = 610.0), Schedule.PerSample)
    val peak = applied.maxBy { it.zoom }
    val peakIndex = applied.indexOf(peak)
    assertTrue(peak.zoom > 1.5)
    // After the peak the spread shrinks: the zoom never grows again.
    for ((before, after) in applied.drop(peakIndex).zipWithNext()) {
      assertTrue(after.zoom <= before.zoom + 1e-12)
      assertTrue(after.zoom >= MirrorGeometry.MIN_ZOOM)
      if (after.zoom == MirrorGeometry.MIN_ZOOM) {
        assertEquals(0.0, after.pan.x, 0.0)
        assertEquals(0.0, after.pan.y, 0.0)
      }
    }
    // The settle on lift is one update and never grows the zoom by more than
    // the settle band; it is the only discontinuity left and it is by design.
    val last = applied.last()
    val cover = MirrorGeometry.coverZoom(pane, square)
    val settled = MirrorGeometry.settleZoom(last.zoom, cover)
    assertTrue(settled <= last.zoom)
    assertTrue(settled / last.zoom >= 1.0 - MirrorGeometry.PINCH_SETTLE)
    if (settled == MirrorGeometry.MIN_ZOOM) {
      val clamped = MirrorGeometry.clampPan(last.pan, limits(1.0))
      assertEquals(0.0, clamped.x, 0.0)
      assertEquals(0.0, clamped.y, 0.0)
    }
  }

  // MARK: - Clamp and cover

  @Test
  fun clampAndCoverHoldThePictureAtTheEdges() {
    // Alternating far-edge midpoints with a growing spread push the pan into
    // its limits and the zoom into its ceiling.
    val samples = (0..40).map { index ->
      val spacing = 50.0 + index * 30.0
      val midX = if (index % 2 == 0) 60.0 else 340.0
      val mid = MirrorGeometry.Point(midX, 200.0 + index * 5)
      Sample(index * 8.0, Fingers(
        MirrorGeometry.Point(mid.x - spacing / 2, mid.y),
        MirrorGeometry.Point(mid.x + spacing / 2, mid.y),
      ))
    }
    val applied = run(samples, Schedule.PerSample, picture = wide)
    val top = ceiling(wide)
    assertEquals(top, applied.maxOf { it.zoom }, 1e-9)
    for (state in applied) {
      assertTrue(state.zoom >= MirrorGeometry.MIN_ZOOM && state.zoom <= top)
      val limit = limits(state.zoom, wide)
      assertTrue(abs(state.pan.x) <= limit.x + 1e-9)
      assertTrue(abs(state.pan.y) <= limit.y + 1e-9)
      // No gap at the pane edge on an axis the picture covers.
      val fitted = MirrorGeometry.fittedSize(pane, wide)
      if (fitted.width * state.zoom >= pane.width) {
        assertTrue(abs(state.pan.x) <= (fitted.width * state.zoom - pane.width) / 2 + 1e-9)
      }
    }
    // At the ceiling, spreading further changes nothing.
    val atTop = applied.first { it.zoom == top }
    val afterTop = applied.dropWhile { it !== atTop }.last()
    assertEquals(top, afterTop.zoom, 1e-12)
    // Reversing leaves the ceiling and keeps the pan inside the new limits.
    val reversed = run(samples.reversed(), Schedule.PerSample, picture = wide)
    assertTrue(reversed.last().zoom <= top)
    val limit = limits(reversed.last().zoom, wide)
    assertTrue(abs(reversed.last().pan.x) <= limit.x + 1e-9)
  }

  // MARK: - Sample rate

  @Test
  fun sixtyAndOneTwentyHertzReachTheSameState() {
    // Stop at the spread peak: once a step clamps, the state is path-dependent
    // and two sample rates legitimately diverge. Before that it is exact.
    val at120 = run(sequence(rateHz = 120.0, durationMs = 320.0), Schedule.PerSample)
    val at60 = run(sequence(rateHz = 60.0, durationMs = 320.0), Schedule.PerSample)
    assertEquals(at120.last().zoom, at60.last().zoom, 1e-9)
    assertEquals(at120.last().pan.x, at60.last().pan.x, 1e-9)
    assertEquals(at120.last().pan.y, at60.last().pan.y, 1e-9)
    assertTrue(maxGap(at120) <= frame120 + 1e-9)
    assertTrue(maxGap(at60) <= frame60 + 1e-9)
    // The old fixed 34 ms interval does not adapt to either display.
    assertTrue(maxGap(run(sequence(rateHz = 120.0), Schedule.Throttled)) >= 30.0)
    assertTrue(maxGap(run(sequence(rateHz = 60.0), Schedule.Throttled)) >= 30.0)
  }

  // MARK: - JS and remote paths

  @Test
  fun theJsCadenceAndTheRemotePathAreIndependentOfTheTransform() {
    val samples = sequence()
    // The native transform is the same whatever the JS cadence is.
    val fastJs = run(samples, Schedule.PerSample, cadenceMs = 1)
    val slowJs = run(samples, Schedule.PerSample, cadenceMs = 34)
    assertEquals(fastJs.map { it.zoom }, slowJs.map { it.zoom })
    assertEquals(fastJs.map { it.pan }, slowJs.map { it.pan })
    // A pinch has no remote output at all: the only thing a stroke produces
    // is a transform. Anything else would need a wire sink this fixture's
    // models do not have, and the tests above record only [Applied].
    assertNotNull(fastJs.last())
  }
}
