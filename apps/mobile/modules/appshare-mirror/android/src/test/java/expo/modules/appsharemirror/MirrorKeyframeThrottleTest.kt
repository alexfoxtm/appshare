package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * The shared kind-44 floor: one write a second per picture, a lift never
 * taken over a recovery, and a recovery that waits for the next opening
 * instead of being lost.
 */
class MirrorKeyframeThrottleTest {
  private val grant = Any()
  private val other = Any()
  private val throttle = MirrorKeyframeThrottle()

  /** Milliseconds as the monotonic nanosecond clock the writer passes. */
  private fun at(ms: Long): Long = ms * 1_000_000L

  @Test
  fun oneWritePerWindowPerPicture() {
    assertEquals(
      MirrorKeyframeThrottle.Decision.Write,
      throttle.offer(grant, MirrorKeyframeReason.RECOVERY, at(0)),
    )
    assertEquals(
      MirrorKeyframeThrottle.Decision.Drop,
      throttle.offer(grant, MirrorKeyframeReason.LIFT, at(999)),
    )
    assertEquals(
      MirrorKeyframeThrottle.Decision.Write,
      throttle.offer(grant, MirrorKeyframeReason.LIFT, at(1_000)),
    )
  }

  @Test
  fun aLiftIsDroppedInsideTheWindowButARecoveryWaits() {
    throttle.offer(grant, MirrorKeyframeReason.LIFT, at(0))
    // The lift wrote; a recovery inside the window owns the next opening.
    assertEquals(
      MirrorKeyframeThrottle.Decision.Wait(at(1_000)),
      throttle.offer(grant, MirrorKeyframeReason.RECOVERY, at(100)),
    )
    // A lift at the opening can never take it from the waiting recovery.
    assertEquals(
      MirrorKeyframeThrottle.Decision.Drop,
      throttle.offer(grant, MirrorKeyframeReason.LIFT, at(1_000)),
    )
    assertEquals(
      MirrorKeyframeThrottle.Decision.Write,
      throttle.offer(grant, MirrorKeyframeReason.RECOVERY, at(1_000)),
    )
    // That write started a new window.
    assertEquals(
      MirrorKeyframeThrottle.Decision.Drop,
      throttle.offer(grant, MirrorKeyframeReason.LIFT, at(1_500)),
    )
    assertEquals(
      MirrorKeyframeThrottle.Decision.Write,
      throttle.offer(grant, MirrorKeyframeReason.RECOVERY, at(2_000)),
    )
  }

  @Test
  fun aSecondRecoveryKeepsTheFirstOpening() {
    throttle.offer(grant, MirrorKeyframeReason.RECOVERY, at(0))
    assertEquals(
      MirrorKeyframeThrottle.Decision.Wait(at(1_000)),
      throttle.offer(grant, MirrorKeyframeReason.RECOVERY, at(200)),
    )
    assertEquals(
      MirrorKeyframeThrottle.Decision.Wait(at(1_000)),
      throttle.offer(grant, MirrorKeyframeReason.RECOVERY, at(400)),
    )
    // The opening delivers once; a further recovery starts the next window.
    assertEquals(
      MirrorKeyframeThrottle.Decision.Write,
      throttle.offer(grant, MirrorKeyframeReason.RECOVERY, at(1_000)),
    )
    assertEquals(
      MirrorKeyframeThrottle.Decision.Wait(at(2_000)),
      throttle.offer(grant, MirrorKeyframeReason.RECOVERY, at(1_000)),
    )
  }

  @Test
  fun aWaitBelongsToItsPicture() {
    throttle.offer(grant, MirrorKeyframeReason.RECOVERY, at(0))
    assertEquals(
      MirrorKeyframeThrottle.Decision.Wait(at(1_000)),
      throttle.offer(grant, MirrorKeyframeReason.RECOVERY, at(100)),
    )
    // Another picture has its own floor and is not covered by this wait.
    assertEquals(
      MirrorKeyframeThrottle.Decision.Write,
      throttle.offer(other, MirrorKeyframeReason.RECOVERY, at(100)),
    )
    assertEquals(
      MirrorKeyframeThrottle.Decision.Wait(at(1_100)),
      throttle.offer(other, MirrorKeyframeReason.RECOVERY, at(200)),
    )
    // The first picture's opening still belongs to it.
    assertEquals(
      MirrorKeyframeThrottle.Decision.Write,
      throttle.offer(grant, MirrorKeyframeReason.RECOVERY, at(1_000)),
    )
  }

  @Test
  fun aLateWakeStartsTheWindowAtTheActualWrite() {
    throttle.offer(grant, MirrorKeyframeReason.RECOVERY, at(0))
    throttle.offer(grant, MirrorKeyframeReason.RECOVERY, at(100))
    // The scheduled wake ran late: the window runs from the write, not the
    // opening it missed.
    assertEquals(
      MirrorKeyframeThrottle.Decision.Write,
      throttle.offer(grant, MirrorKeyframeReason.RECOVERY, at(1_500)),
    )
    assertEquals(
      MirrorKeyframeThrottle.Decision.Drop,
      throttle.offer(grant, MirrorKeyframeReason.LIFT, at(2_000)),
    )
    assertEquals(
      MirrorKeyframeThrottle.Decision.Write,
      throttle.offer(grant, MirrorKeyframeReason.LIFT, at(2_500)),
    )
  }

  @Test
  fun aNewGrantIsANewInterruption() {
    assertEquals(
      MirrorKeyframeThrottle.Decision.Write,
      throttle.offer(grant, MirrorKeyframeReason.RECOVERY, at(0)),
    )
    assertEquals(
      MirrorKeyframeThrottle.Decision.Write,
      throttle.offer(other, MirrorKeyframeReason.RECOVERY, at(100)),
    )
    assertEquals(
      MirrorKeyframeThrottle.Decision.Wait(at(1_100)),
      throttle.offer(other, MirrorKeyframeReason.RECOVERY, at(200)),
    )
  }

  @Test
  fun retiringDropsTheWaitingRecoveryButKeepsTheWindow() {
    throttle.offer(grant, MirrorKeyframeReason.RECOVERY, at(0))
    assertEquals(
      MirrorKeyframeThrottle.Decision.Wait(at(1_000)),
      throttle.offer(grant, MirrorKeyframeReason.RECOVERY, at(200)),
    )
    // Before retiring, a lift can never take the recovery's opening.
    assertEquals(
      MirrorKeyframeThrottle.Decision.Drop,
      throttle.offer(grant, MirrorKeyframeReason.LIFT, at(999)),
    )
    throttle.retire()
    // The waiting recovery is gone...
    assertEquals(
      MirrorKeyframeThrottle.Decision.Write,
      throttle.offer(grant, MirrorKeyframeReason.LIFT, at(1_000)),
    )
    // ...but the floor still counts from the write that went out.
    assertEquals(
      MirrorKeyframeThrottle.Decision.Drop,
      throttle.offer(grant, MirrorKeyframeReason.LIFT, at(1_001)),
    )
  }

  @Test
  fun theIntervalIsConfigurable() {
    val fast = MirrorKeyframeThrottle(minInterval = 100)
    assertEquals(MirrorKeyframeThrottle.Decision.Write, fast.offer(grant, MirrorKeyframeReason.RECOVERY, 0))
    assertEquals(MirrorKeyframeThrottle.Decision.Drop, fast.offer(grant, MirrorKeyframeReason.LIFT, 50))
    assertEquals(MirrorKeyframeThrottle.Decision.Write, fast.offer(grant, MirrorKeyframeReason.LIFT, 100))
  }
}
