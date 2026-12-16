package expo.modules.appsharemirror

import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MirrorReconnectPolicyTest {
  @Test
  fun delayCurveDoublesThenCapsAtFifteenSeconds() {
    val curve = (1..6).map { MirrorReconnectPolicy.delayMillis(it, jitter = 0.0) }
    assertEquals(listOf(1_000, 2_000, 4_000, 8_000, 15_000, 15_000), curve)
    assertEquals(15_000, MirrorReconnectPolicy.delayMillis(0, jitter = 0.0))
  }

  @Test
  fun jitterIsClampedToTwentyPercent() {
    assertEquals(1_200, MirrorReconnectPolicy.delayMillis(1, jitter = 1.0))
    assertEquals(800, MirrorReconnectPolicy.delayMillis(1, jitter = -1.0))
    assertEquals(1_200, MirrorReconnectPolicy.delayMillis(1, jitter = 9.0))
    assertEquals(800, MirrorReconnectPolicy.delayMillis(1, jitter = -9.0))
    assertEquals(2_400, MirrorReconnectPolicy.delayMillis(2, jitter = 1.0))
    assertEquals(18_000, MirrorReconnectPolicy.delayMillis(5, jitter = 1.0))
  }

  @Test
  fun defaultsAreTheAgreedBounds() {
    val policy = MirrorReconnectPolicy()
    assertEquals(5, policy.maxAttempts)
    assertEquals(30.seconds, policy.stableAfter)
    assertEquals(2.seconds, policy.fastFloor)
  }

  @Test
  fun aStableLinkRetriesAtOnceThenKeepsTheOldCurve() {
    val policy = MirrorReconnectPolicy(delay = { attempt -> attempt.seconds })
    // A stable link's first drop is immediate; later tries are the old steps.
    assertEquals(Duration.ZERO, policy.waitBefore(attempt = 1, stableLink = true))
    assertEquals(2.seconds, policy.waitBefore(attempt = 2, stableLink = true))
    assertEquals(3.seconds, policy.waitBefore(attempt = 3, stableLink = true))
    // An unstable link keeps the plain backoff from its first try.
    assertEquals(1.seconds, policy.waitBefore(attempt = 1, stableLink = false))
    assertEquals(2.seconds, policy.waitBefore(attempt = 2, stableLink = false))
  }

  @Test
  fun fastRetriesNeverComeSoonerThanTheFloor() {
    val policy = MirrorReconnectPolicy()
    assertTrue(policy.fastRetryAllowed(nowNanos = 0, lastFastNanos = null))
    // Just under two seconds is refused; exactly two is allowed.
    assertFalse(policy.fastRetryAllowed(nowNanos = 1_999_000_000, lastFastNanos = 0))
    assertTrue(policy.fastRetryAllowed(nowNanos = 2_000_000_000, lastFastNanos = 0))
    assertFalse(policy.fastRetryAllowed(nowNanos = 2_500_000_000, lastFastNanos = 1_000_000_000))
    assertTrue(policy.fastRetryAllowed(nowNanos = 3_000_000_000, lastFastNanos = 1_000_000_000))
  }

  @Test
  fun theFloorIsInjectableAndOnlyTheMeteredOverlayIsDenied() {
    val patient = MirrorReconnectPolicy(fastFloor = 5.seconds)
    assertFalse(patient.fastRetryAllowed(nowNanos = 4_999_000_000, lastFastNanos = 0))
    assertTrue(patient.fastRetryAllowed(nowNanos = 5_000_000_000, lastFastNanos = 0))

    val policy = MirrorReconnectPolicy()
    assertEquals(MirrorOverlayCost.UNKNOWN, policy.overlayCost())
    assertTrue(policy.allowsOverlayRetry(MirrorOverlayCost.UNKNOWN))
    assertTrue(policy.allowsOverlayRetry(MirrorOverlayCost.UNMETERED))
    assertFalse(policy.allowsOverlayRetry(MirrorOverlayCost.METERED))
  }
}
