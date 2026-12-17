package expo.modules.appsharemirror

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Double-tap detection's pure side: two quick, close tap lifts complete a
 * double, everything else starts a fresh pair or is forgotten.
 *
 * The view owns the touch stream and feeds this class exactly the taps the
 * existing classifier committed as taps.
 */
class MirrorDoubleTapTest {
  private fun detector(
    timeoutMs: Long = MirrorDoubleTap.DOUBLE_TAP_TIMEOUT_MS,
    slop: Double = MirrorDoubleTap.DOUBLE_TAP_SLOP,
  ) = MirrorDoubleTap(timeoutMs, slop)

  @Test
  fun aSingleTapIsNotADouble() {
    val doubleTap = detector()
    assertFalse(doubleTap.tap(100.0, 200.0, 1_000L))
  }

  @Test
  fun twoQuickCloseTapsCompleteADouble() {
    val doubleTap = detector()
    assertFalse(doubleTap.tap(100.0, 200.0, 1_000L))
    assertTrue(doubleTap.tap(104.0, 203.0, 1_150L))
  }

  @Test
  fun aCompletingTapConsumesThePair() {
    val doubleTap = detector()
    assertFalse(doubleTap.tap(100.0, 200.0, 1_000L))
    assertTrue(doubleTap.tap(100.0, 200.0, 1_100L))
    // A triple tap is tap, double, tap — never double, double.
    assertFalse(doubleTap.tap(100.0, 200.0, 1_200L))
    assertTrue(doubleTap.tap(100.0, 200.0, 1_300L))
  }

  @Test
  fun aLateSecondTapStartsAFreshPair() {
    val doubleTap = detector(timeoutMs = 300L)
    assertFalse(doubleTap.tap(100.0, 200.0, 1_000L))
    assertFalse(doubleTap.tap(100.0, 200.0, 1_301L))
    // ...which can still complete with the next quick tap.
    assertTrue(doubleTap.tap(100.0, 200.0, 1_400L))
  }

  @Test
  fun theTimeoutIsInclusive() {
    val doubleTap = detector(timeoutMs = 300L)
    assertFalse(doubleTap.tap(100.0, 200.0, 1_000L))
    assertTrue(doubleTap.tap(100.0, 200.0, 1_300L))
  }

  @Test
  fun aFarSecondTapStartsAFreshPair() {
    val doubleTap = detector(slop = 24.0)
    assertFalse(doubleTap.tap(100.0, 200.0, 1_000L))
    assertFalse(doubleTap.tap(200.0, 200.0, 1_100L))
    // ...which can still complete with the next close tap.
    assertTrue(doubleTap.tap(204.0, 200.0, 1_200L))
  }

  @Test
  fun theSlopIsInclusive() {
    val doubleTap = detector(slop = 24.0)
    assertFalse(doubleTap.tap(100.0, 200.0, 1_000L))
    assertTrue(doubleTap.tap(124.0, 200.0, 1_100L))
  }

  @Test
  fun cancelForgetsTheFirstTap() {
    val doubleTap = detector()
    assertFalse(doubleTap.tap(100.0, 200.0, 1_000L))
    doubleTap.cancel()
    assertFalse(doubleTap.tap(100.0, 200.0, 1_100L))
  }

  @Test
  fun degeneratePositionsNeverComplete() {
    val doubleTap = detector()
    assertFalse(doubleTap.tap(100.0, 200.0, 1_000L))
    for (bad in listOf(
      Pair(Double.NaN, 200.0),
      Pair(100.0, Double.NaN),
      Pair(Double.POSITIVE_INFINITY, 200.0),
      Pair(100.0, Double.NEGATIVE_INFINITY),
    )) {
      assertFalse("second tap $bad must not complete", doubleTap.tap(bad.first, bad.second, 1_100L))
    }
  }

  @Test
  fun aBackwardsClockStartsAFreshPair() {
    val doubleTap = detector()
    assertFalse(doubleTap.tap(100.0, 200.0, 1_000L))
    assertFalse(doubleTap.tap(100.0, 200.0, 999L))
  }
}
