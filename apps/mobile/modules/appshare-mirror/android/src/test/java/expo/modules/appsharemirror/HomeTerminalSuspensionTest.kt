package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Synthetic offline vectors for the bounded foreground-loss state. No view,
 * ticket, socket, PTY or device is involved.
 */
class HomeTerminalSuspensionTest {
  @Test
  fun aRepeatNeverExtendsTheBound() {
    val suspension = HomeTerminalSuspension(1_000)
    assertFalse(suspension.isSuspended)
    assertTrue(suspension.suspend(10))
    // A second blur/background callback keeps the first instant.
    assertFalse(suspension.suspend(900))
    assertEquals(500, suspension.remainingMillis(510))
    assertFalse(suspension.expired(510))
  }

  @Test
  fun resumeInsideTheBoundKeepsTheSameOwner() {
    val suspension = HomeTerminalSuspension(1_000)
    suspension.suspend(0)
    assertEquals(HomeTerminalSuspension.Resume.RESUMED, suspension.resume(999))
    assertFalse(suspension.isSuspended)
  }

  @Test
  fun resumeAfterTheBoundExpires() {
    val suspension = HomeTerminalSuspension(1_000)
    suspension.suspend(0)
    assertEquals(HomeTerminalSuspension.Resume.EXPIRED, suspension.resume(1_000))
    assertFalse(suspension.isSuspended)
  }

  @Test
  fun aFrozenProcessCannotResumePastTheBound() {
    // The expiry callback may never run while the process is frozen: resume is
    // the second fence and must still refuse to revive the owner.
    val suspension = HomeTerminalSuspension(1_000)
    suspension.suspend(0)
    assertTrue(suspension.expired(10_000))
    assertEquals(0, suspension.remainingMillis(10_000))
    assertEquals(HomeTerminalSuspension.Resume.EXPIRED, suspension.resume(10_000))
  }

  @Test
  fun aLockedOrNonInteractiveDisplayIsNeverASuspension() {
    assertTrue(HomeTerminalSuspension.isLocked(interactive = false, keyguardLocked = false))
    assertTrue(HomeTerminalSuspension.isLocked(interactive = true, keyguardLocked = true))
    assertFalse(HomeTerminalSuspension.isLocked(interactive = true, keyguardLocked = false))
  }

  @Test
  fun aLaterSuspensionAfterResumeStartsFresh() {
    val suspension = HomeTerminalSuspension(1_000)
    suspension.suspend(0)
    suspension.resume(500)
    suspension.suspend(2_000)
    assertEquals(HomeTerminalSuspension.Resume.RESUMED, suspension.resume(2_500))
  }

  @Test
  fun clearEndsTheSuspensionWithoutRevivingIt() {
    val suspension = HomeTerminalSuspension(1_000)
    suspension.suspend(0)
    suspension.clear()
    assertFalse(suspension.isSuspended)
    assertFalse(suspension.expired(10_000))
  }

  @Test
  fun theProductionBoundIsTwoMinutes() {
    // The vectors above inject a short bound; the shipped policy is pinned
    // here so a changed constant cannot pass every test silently.
    assertEquals(120_000L, HomeTerminalSuspension.BOUND_MILLIS)
  }
}
