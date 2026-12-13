package expo.modules.appsharemirror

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
  }

  @Test
  fun onlyAKnownMeteredOverlayIsDeniedByDefault() {
    val policy = MirrorReconnectPolicy()
    assertEquals(MirrorOverlayCost.UNKNOWN, policy.overlayCost())
    assertTrue(policy.allowsOverlayRetry(MirrorOverlayCost.UNKNOWN))
    assertTrue(policy.allowsOverlayRetry(MirrorOverlayCost.UNMETERED))
    assertFalse(policy.allowsOverlayRetry(MirrorOverlayCost.METERED))
  }
}
