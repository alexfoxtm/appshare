package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * The pinch cost accumulator: independent counters, an exact running total,
 * a max that never decreases, a clean reset, and the one summary line.
 */
class MirrorFrameStatsTest {
  @Test fun freshAccumulatorIsEmpty() {
    val stats = MirrorFrameStats()
    assertEquals(0, stats.samples)
    assertEquals(0, stats.applies)
    assertEquals(0, stats.emits)
    assertEquals(0, stats.coalesced)
    assertEquals(0L, stats.totalNanos)
    assertEquals(0L, stats.maxNanos)
    assertNull(stats.summary())
  }

  @Test fun countersAreIndependent() {
    val stats = MirrorFrameStats()
    stats.sample()
    stats.sample()
    stats.applied(1_000)
    stats.emitted()
    stats.coalesced()
    assertEquals(2, stats.samples)
    assertEquals(1, stats.applies)
    assertEquals(1, stats.emits)
    assertEquals(1, stats.coalesced)
  }

  @Test fun totalSumsEveryMeasurementAndMaxKeepsTheLargest() {
    val stats = MirrorFrameStats()
    stats.applied(1_000)
    stats.applied(5_000)
    stats.applied(2_000)
    assertEquals(3, stats.applies)
    assertEquals(8_000L, stats.totalNanos)
    assertEquals(5_000L, stats.maxNanos)
  }

  @Test fun maxNeverDecreasesOnLaterSmallerSamples() {
    val stats = MirrorFrameStats()
    stats.applied(9_000)
    stats.applied(1)
    stats.applied(0)
    stats.applied(-4)
    assertEquals(9_000L, stats.maxNanos)
    assertEquals(9_001L, stats.totalNanos)
  }

  @Test fun nonPositiveMeasurementCountsTheApplyOnly() {
    val stats = MirrorFrameStats()
    stats.applied(0)
    stats.applied(-100)
    assertEquals(2, stats.applies)
    assertEquals(0L, stats.totalNanos)
    assertEquals(0L, stats.maxNanos)
  }

  @Test fun manySamplesDoNotDrift() {
    val stats = MirrorFrameStats()
    repeat(10_000) { stats.applied(12_345) }
    assertEquals(10_000, stats.applies)
    assertEquals(123_450_000L, stats.totalNanos)
    assertEquals(12_345L, stats.maxNanos)
  }

  @Test fun resetClearsEveryCounter() {
    val stats = MirrorFrameStats()
    stats.sample()
    stats.applied(7_000)
    stats.emitted()
    stats.coalesced()
    stats.reset()
    assertEquals(0, stats.samples)
    assertEquals(0, stats.applies)
    assertEquals(0, stats.emits)
    assertEquals(0, stats.coalesced)
    assertEquals(0L, stats.totalNanos)
    assertEquals(0L, stats.maxNanos)
    assertNull(stats.summary())
  }

  @Test fun summaryTruncatesNanosecondsToWholeMicroseconds() {
    val stats = MirrorFrameStats()
    stats.sample()
    stats.applied(1_999)
    stats.applied(5_000)
    stats.emitted()
    stats.coalesced()
    assertEquals(
      "cap.pinch.samples=1 apply=2 emit=1 coalesced=1 maxUs=5 totalUs=6",
      stats.summary(),
    )
  }

  @Test fun noPinchSampleMeansNoSummaryEvenWithViewportCounts() {
    val stats = MirrorFrameStats()
    stats.emitted()
    stats.coalesced()
    assertNull(stats.summary())
  }
}
