package expo.modules.appsharemirror

import org.junit.After
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * Synthetic offline vectors for the one-use Terminal admission. No view,
 * ticket, socket, PTY or device is involved.
 */
class HomeTerminalAdmissionTest {
  private val owner = "terminal-test-1"
  private val mac = "0123456789ABCDEF"
  private val revision = "rev_1"

  @Before
  fun setUp() = HomeTerminalAdmission.invalidate()

  @After
  fun tearDown() = HomeTerminalAdmission.invalidate()

  @Test
  fun reservesTakesAndFencesOnce() {
    assertTrue(HomeTerminalAdmission.reserve(owner, mac, revision, installed = true))
    // Another owner is busy while this reservation is live.
    assertFalse(HomeTerminalAdmission.reserve("terminal-test-2", mac, revision, installed = true))
    // Only the exact tuple is taken, once.
    assertFalse(HomeTerminalAdmission.take("terminal-test-2", mac, revision))
    assertTrue(HomeTerminalAdmission.take(owner, mac, revision))
    assertFalse(HomeTerminalAdmission.take(owner, mac, revision))
    // Cancel fences at once; a taken owner is final.
    assertTrue(HomeTerminalAdmission.cancel(owner))
    assertFalse(HomeTerminalAdmission.isLive(owner))
    assertFalse(HomeTerminalAdmission.reserve(owner, mac, revision, installed = true))
    // Only a new owner replaces a retired one.
    HomeTerminalAdmission.retire(owner)
    assertTrue(HomeTerminalAdmission.reserve("terminal-test-3", mac, revision, installed = true))
  }

  @Test
  fun cancelledOwnerStaysSpentAcrossInterveningReservations() {
    assertTrue(HomeTerminalAdmission.reserve(owner, mac, revision, installed = true))
    assertFalse(HomeTerminalAdmission.cancel(owner))
    assertTrue(HomeTerminalAdmission.reserve("terminal-test-2", mac, revision, installed = true))
    assertFalse(HomeTerminalAdmission.cancel("terminal-test-2"))
    // The first owner was cancelled before take; an intervening reservation
    // must not hand it a fresh one.
    assertFalse(HomeTerminalAdmission.reserve(owner, mac, revision, installed = true))
    assertFalse(HomeTerminalAdmission.take(owner, mac, revision))
  }

  @Test
  fun takenClaimNeverTransfersToALaterReservation() {
    assertTrue(HomeTerminalAdmission.reserve(owner, mac, revision, installed = true))
    val claim = checkNotNull(HomeTerminalAdmission.claim(owner, mac, revision, null))
    assertTrue(HomeTerminalAdmission.cancel(owner))
    HomeTerminalAdmission.retire(claim)
    assertTrue(HomeTerminalAdmission.reserve("terminal-test-2", mac, revision, installed = true))
    assertFalse(HomeTerminalAdmission.isLive(claim))
    assertTrue(HomeTerminalAdmission.isLive("terminal-test-2"))
  }

  @Test
  fun backgroundKeepsATakenClaimHeldButNeverLive() {
    val module = Any()
    HomeTerminalAdmission.bindModule(module, resumed = true)
    assertTrue(HomeTerminalAdmission.reserve(owner, mac, revision, installed = true, module = module))
    val claim = checkNotNull(HomeTerminalAdmission.claim(owner, mac, revision, module))

    // A short foreground loss holds the exact claim, but nothing may start,
    // type or reserve through it.
    HomeTerminalAdmission.setForeground(module, false)
    assertTrue(HomeTerminalAdmission.isHeld(claim))
    assertFalse(HomeTerminalAdmission.isLive(claim))
    assertFalse(HomeTerminalAdmission.reserve("terminal-test-2", mac, revision, installed = true, module = module))

    // Coming back revalidates the same claim; it is never a new one.
    HomeTerminalAdmission.setForeground(module, true)
    assertTrue(HomeTerminalAdmission.isLive(claim))

    // An explicit cancel while backgrounded is final, even after returning.
    HomeTerminalAdmission.setForeground(module, false)
    HomeTerminalAdmission.cancel(owner, module)
    HomeTerminalAdmission.setForeground(module, true)
    assertFalse(HomeTerminalAdmission.isHeld(claim))
    assertFalse(HomeTerminalAdmission.isLive(claim))
  }

  @Test
  fun anUntakenReservationCannotStartAfterBackground() {
    val module = Any()
    HomeTerminalAdmission.bindModule(module, resumed = true)
    assertTrue(HomeTerminalAdmission.reserve(owner, mac, revision, installed = true, module = module))
    HomeTerminalAdmission.setForeground(module, false)
    assertFalse(HomeTerminalAdmission.isLive(owner))
    HomeTerminalAdmission.setForeground(module, true)
    assertFalse(HomeTerminalAdmission.isLive(owner))
    assertTrue(HomeTerminalAdmission.claim(owner, mac, revision, module) == null)
    assertFalse(HomeTerminalAdmission.reserve(owner, mac, revision, installed = true, module = module))
    assertTrue(HomeTerminalAdmission.reserve("fresh", mac, revision, installed = true, module = module))
  }

  @Test
  fun shadeBlurRetiresOnlyTheUntakenReservation() {
    val module = Any()
    HomeTerminalAdmission.bindModule(module, resumed = true)
    assertTrue(HomeTerminalAdmission.reserve(owner, mac, revision, installed = true, module = module))
    HomeTerminalAdmission.setWindowFocused(Any(), false)
    assertTrue(HomeTerminalAdmission.isLive(owner))
    HomeTerminalAdmission.setWindowFocused(module, false)
    assertFalse(HomeTerminalAdmission.isLive(owner))
    assertFalse(HomeTerminalAdmission.reserve("blocked", mac, revision, installed = true, module = module))
    HomeTerminalAdmission.setWindowFocused(module, true)
    assertTrue(HomeTerminalAdmission.claim(owner, mac, revision, module) == null)
    assertTrue(HomeTerminalAdmission.reserve("fresh", mac, revision, installed = true, module = module))
    val opened = checkNotNull(HomeTerminalAdmission.claim("fresh", mac, revision, module))
    HomeTerminalAdmission.setWindowFocused(module, false)
    assertTrue(HomeTerminalAdmission.isHeld(opened))
    HomeTerminalAdmission.setWindowFocused(module, true)
    assertTrue(HomeTerminalAdmission.isLive(opened))
  }

  @Test
  fun refusesInvalidUninstalledAndLateOwners() {
    assertFalse(HomeTerminalAdmission.reserve(owner, mac, revision, installed = false))
    assertFalse(HomeTerminalAdmission.reserve("bad owner!", mac, revision, installed = true))
    assertFalse(HomeTerminalAdmission.reserve(owner, "not-a-mac-id", revision, installed = true))
    assertFalse(HomeTerminalAdmission.reserve(owner, mac, "", installed = true))
    assertFalse(HomeTerminalAdmission.take(owner, mac, revision))
  }
}
