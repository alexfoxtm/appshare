package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.lang.management.ManagementFactory

/**
 * The per-sample path costs the same at the first sample and after a minute of
 * pinching: no per-sample allocation, no state that grows, and a frame-time
 * histogram that tells the old 30 Hz transform cadence from the per-sample one.
 */
class MirrorPinchSmoothnessTest {
  private val pane = MirrorGeometry.Size(400.0, 800.0)
  private val picture = MirrorGeometry.Size(1440.0, 900.0)
  private val fitted = MirrorGeometry.fittedSize(pane, picture)
  private val ceiling = MirrorGeometry.maxZoom(MirrorGeometry.coverZoom(pane, picture))

  private fun stroke() = MirrorPinchStroke(
    pane = pane,
    picture = picture,
    ceiling = ceiling,
    startZoom = MirrorGeometry.MIN_ZOOM,
    startPan = MirrorGeometry.Point.ZERO,
    spacing = 40.0,
    mid = MirrorGeometry.Point(200.0, 400.0),
  )

  /**
   * Bytes allocated by this thread so far, or null when the JVM cannot say.
   * The measurement itself happens outside the measured loop.
   */
  private fun allocatedBytes(): Long? {
    val bean = ManagementFactory.getThreadMXBean() as? com.sun.management.ThreadMXBean
      ?: return null
    if (!bean.isThreadAllocatedMemorySupported) return null
    bean.isThreadAllocatedMemoryEnabled = true
    return bean.getThreadAllocatedBytes(Thread.currentThread().id)
  }

  /**
   * Runs [sample] twice - a warmup and a measured window - and returns the
   * bytes allocated per call in the measured window. No argument is passed:
   * a lambda with a primitive parameter would box it and measure the harness
   * instead of the code under test.
   */
  private fun bytesPerSample(count: Int, sample: () -> Unit): Double? {
    repeat(2_000) { sample() }
    val start = allocatedBytes() ?: return null
    repeat(count) { sample() }
    val end = allocatedBytes() ?: return null
    return (end - start).toDouble() / count
  }

  @Test
  fun aPinchSampleAllocatesNothing() {
    val stroke = stroke()
    var spacing = 40.0
    val perSample = bytesPerSample(20_000) {
      spacing += 0.01
      stroke.sample(spacing, 200.0 + spacing, 400.0)
    }
    assumeTrue("no thread allocation counter on this JVM", perSample != null)
    assertTrue(
      "a pinch sample allocated ${perSample} bytes; it must reuse its state",
      perSample!! < 8.0,
    )
  }

  @Test
  fun aSurfaceTransformAllocatesNothing() {
    val transform = MirrorSurfaceTransform()
    var zoom = 1.0
    val perSample = bytesPerSample(20_000) {
      zoom += 0.0001
      transform.compute(pane, picture, zoom, 3.0, -2.0, 3.0f)
    }
    assumeTrue("no thread allocation counter on this JVM", perSample != null)
    assertTrue(
      "a transform sample allocated ${perSample} bytes; it must write fields only",
      perSample!! < 8.0,
    )
  }

  @Test
  fun theAllocationFreeStepIsTheSameArithmeticAsTheReference() {
    val out = MirrorGeometry.ZoomState()
    var zoom = 1.0
    var panX = 0.0
    var panY = 0.0
    var fromX = 200.0
    var fromY = 400.0
    var spacing = 40.0
    repeat(2_000) { index ->
      spacing += if (index % 50 < 25) 1.5 else -1.0
      val toX = fromX + 3.0
      val toY = fromY - 2.0
      val expected = MirrorGeometry.pinchStep(
        zoom, MirrorGeometry.Point(panX, panY), pane, fitted, ceiling,
        MirrorGeometry.Point(fromX, fromY), MirrorGeometry.Point(toX, toY), spacing / 40.0,
      )
      MirrorGeometry.pinchStepInto(
        zoom, panX, panY, pane, fitted, ceiling, fromX, fromY, toX, toY, spacing / 40.0, out,
      )
      assertEquals(expected.zoom, out.zoom, 0.0)
      assertEquals(expected.pan.x, out.panX, 0.0)
      assertEquals(expected.pan.y, out.panY, 0.0)
      zoom = out.zoom
      panX = out.panX
      panY = out.panY
      fromX = toX
      fromY = toY
    }
  }

  // MARK: - Frame-time signature

  /**
   * Applied-transform timestamps as the display would see them: at [sampleHz]
   * for per-sample application, or at the 34 ms JS cadence that used to gate
   * the matrix ([MirrorEmitCadence.INTERVAL_MS]).
   */
  private fun timestamps(sampleHz: Double, durationMs: Int): List<Long> {
    val step = 1_000.0 / sampleHz
    val out = mutableListOf<Long>()
    var at = 0.0
    while (at < durationMs) {
      out += (at * FrameTimeHistogram.NANOS_PER_MS).toLong()
      at += step
    }
    return out
  }

  private fun summaryOf(stamps: List<Long>, budgetNanos: Long = FrameTimeHistogram.DEFAULT_BUDGET_NANOS) =
    FrameTimeHistogram().apply { stamps.forEach { record(it) } }.summary(budgetNanos)

  @Test
  fun perSampleUpdatesFillA120HzFrameAndTheOldCadenceDoesNot() {
    val perSample = summaryOf(timestamps(240.0, 1_000))
    val throttled = summaryOf(timestamps(1_000.0 / MirrorEmitCadence.INTERVAL_MS, 1_000))
    // A 240 Hz sample stream: every gap is one 120 Hz frame or less.
    assertTrue("per-sample p99 ${perSample.p99Ms}", perSample.p99Ms <= 8.0)
    assertEquals(0L, perSample.overBudget)
    // The old cadence: the display waits ~34 ms for the next matrix.
    assertTrue("throttled p50 ${throttled.p50Ms}", throttled.p50Ms >= 30.0)
    assertEquals(throttled.frames, throttled.overBudget)
  }

  @Test
  fun aSixtyHertzStreamMissesTheOneTwentyBudget() {
    val sixty = summaryOf(timestamps(60.0, 1_000))
    assertEquals(sixty.frames, sixty.overBudget)
    // The same stream under a 60 Hz budget fits.
    assertEquals(0L, summaryOf(timestamps(60.0, 1_000), budgetNanos = 17_000_000L).overBudget)
  }

  @Test
  fun oneStallShowsAsOneOverBudgetFrame() {
    val stamps = timestamps(240.0, 500).toMutableList()
    val stallAt = stamps.size / 2
    for (index in stallAt until stamps.size) stamps[index] += 25 * FrameTimeHistogram.NANOS_PER_MS
    val summary = summaryOf(stamps)
    // One late frame: the gap at the stall is the 25 ms delay plus the
    // sample period, every other gap is untouched.
    assertEquals(1L, summary.overBudget)
    assertTrue("max ${summary.maxMs}", summary.maxMs >= 25.0)
  }

  @Test
  fun theHistogramIsBoundedHoweverLongTheRunIs() {
    val histogram = FrameTimeHistogram()
    var stamp = 0L
    repeat(1_000_000) {
      stamp += 4_166_667L
      histogram.record(stamp)
    }
    // Every record after the first produces one gap; the bucket array is
    // fixed, so the millionth is as cheap as the second.
    assertEquals(999_999L, histogram.samples)
    val summary = histogram.summary()
    assertEquals(999_999L, summary.frames)
    assertEquals(0L, summary.overBudget)
  }
}
