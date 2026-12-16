package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The slow-link rule alone: a still desktop, a slow stretch and its clear, a
 * recovering decoder, a reconnect, and a baseline a slow stretch must not
 * poison. The same vectors as MirrorSlowLinkProbe.swift.
 */
class MirrorSlowLinkTest {
  /** Feeds one sample a second from [start] and returns the last verdict. */
  private fun run(
    rule: MirrorSlowLinkRule,
    from: Int,
    count: Int,
    rtt: Int,
    recovering: Boolean = false,
    sharing: Boolean = true,
  ): Boolean {
    var verdict = false
    for (index in 0 until count) {
      verdict = rule.sample(
        at = (from + index * 1_000).toLong(),
        rttMillis = rtt.toLong(),
        recovering = recovering,
        sharing = sharing,
      )
    }
    return verdict
  }

  @Test
  fun aStillDesktopIsNotSlow() {
    // A still desktop sends no frames, but its pongs stay fast: the rule has
    // no frame input at all, so ten quiet seconds never read as slow.
    val rule = MirrorSlowLinkRule()
    assertFalse(run(rule, from = 0, count = 10, rtt = 20))
    assertEquals(20, rule.baselineMillis())
  }

  @Test
  fun slowReportsAfterTwoSecondsAndClearsAfterThree() {
    val rule = MirrorSlowLinkRule()
    run(rule, from = 0, count = 5, rtt = 20)
    assertFalse("one slow sample is not enough", run(rule, from = 5_000, count = 1, rtt = 400))
    assertFalse("still under the dwell", run(rule, from = 6_000, count = 1, rtt = 400))
    assertTrue("two seconds over the threshold reports slow", run(rule, from = 7_000, count = 1, rtt = 400))

    assertTrue("one fast sample does not clear", run(rule, from = 8_000, count = 1, rtt = 20))
    assertTrue("two fast samples do not clear", run(rule, from = 9_000, count = 1, rtt = 20))
    assertTrue("still slow before three seconds", run(rule, from = 10_000, count = 1, rtt = 20))
    assertFalse("three seconds back under clears", run(rule, from = 11_000, count = 1, rtt = 20))
    assertEquals("the slow stretch never entered the baseline", 20, rule.baselineMillis())
  }

  @Test
  fun aRecoveringDecoderIsNeverSlow() {
    val rule = MirrorSlowLinkRule()
    run(rule, from = 0, count = 5, rtt = 20)
    assertFalse(run(rule, from = 5_000, count = 5, rtt = 2_000, recovering = true))
    assertFalse(rule.isSlow)
  }

  @Test
  fun aReconnectResetsTheEpisode() {
    val rule = MirrorSlowLinkRule()
    run(rule, from = 0, count = 5, rtt = 20)
    assertTrue("slow before the reconnect", run(rule, from = 5_000, count = 3, rtt = 400))
    assertFalse("leaving clears", run(rule, from = 8_000, count = 1, rtt = 400, sharing = false))
    assertEquals("a reconnect drops the baseline", 0, rule.baselineMillis())
    assertFalse("the dwell starts over after a reconnect", run(rule, from = 9_000, count = 2, rtt = 400))
    run(rule, from = 11_000, count = 20, rtt = 20)
    assertTrue("and reports again after it", run(rule, from = 31_000, count = 3, rtt = 400))
  }

  @Test
  fun aSlowStretchNeverPoisonsTheBaseline() {
    val rule = MirrorSlowLinkRule()
    run(rule, from = 0, count = 5, rtt = 20)
    run(rule, from = 5_000, count = 30, rtt = 1_000)
    run(rule, from = 35_000, count = 3, rtt = 20)
    assertEquals("thirty slow seconds are not a baseline", 20, rule.baselineMillis())
    assertTrue("300 ms is still slow after the stretch", run(rule, from = 38_000, count = 2, rtt = 300))
  }

  @Test
  fun aSteadySlowRouteIsNotSlowAgainstItself() {
    val rule = MirrorSlowLinkRule()
    assertFalse(run(rule, from = 0, count = 10, rtt = 500))
    assertEquals(500, rule.baselineMillis())
  }
}
