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

  private class WindowFixture {
    val module = Any()
    val window = Any()
    val observer = Any()

    init {
      HomeTerminalAdmission.bindModule(module, resumed = true)
      HomeTerminalAdmission.observeWindow(module, window, observer, focused = true)
    }
  }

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
    val fixture = WindowFixture()
    val module = fixture.module
    val window = fixture.window
    assertTrue(HomeTerminalAdmission.reserve(owner, mac, revision, installed = true, module = module, window = window))
    val claim = checkNotNull(HomeTerminalAdmission.claim(owner, mac, revision, module, window))

    // A short foreground loss holds the exact claim, but nothing may start,
    // type or reserve through it.
    HomeTerminalAdmission.setForeground(module, false)
    assertTrue(HomeTerminalAdmission.isHeld(claim))
    assertFalse(HomeTerminalAdmission.isLive(claim))
    assertFalse(HomeTerminalAdmission.reserve("terminal-test-2", mac, revision, installed = true, module = module, window = window))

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
    val fixture = WindowFixture()
    val module = fixture.module
    val window = fixture.window
    assertTrue(HomeTerminalAdmission.reserve(owner, mac, revision, installed = true, module = module, window = window))
    HomeTerminalAdmission.setForeground(module, false)
    assertFalse(HomeTerminalAdmission.isLive(owner))
    HomeTerminalAdmission.setForeground(module, true)
    assertFalse(HomeTerminalAdmission.isLive(owner))
    assertTrue(HomeTerminalAdmission.claim(owner, mac, revision, module, window) == null)
    assertFalse(HomeTerminalAdmission.reserve(owner, mac, revision, installed = true, module = module, window = window))
    assertTrue(HomeTerminalAdmission.reserve("fresh", mac, revision, installed = true, module = module, window = window))
  }

  @Test
  fun physicalBlurAndReturnBeforeAnyForwardedEventSpendsOnlyTheUntakenOwner() {
    val fixture = WindowFixture()
    val module = fixture.module
    val window = fixture.window
    assertTrue(HomeTerminalAdmission.reserve(owner, mac, revision, installed = true, module = module, window = window))
    HomeTerminalAdmission.setWindowFocused(module, Any(), false)
    assertTrue(HomeTerminalAdmission.isLive(owner))
    // Both events come from the decor in the same foreground lifetime.
    // Expo/RN may not have forwarded either when the view next tries to claim.
    HomeTerminalAdmission.setWindowFocused(module, fixture.observer, false)
    assertFalse(HomeTerminalAdmission.isLive(owner))
    assertFalse(HomeTerminalAdmission.reserve("blocked", mac, revision, installed = true, module = module, window = window))
    HomeTerminalAdmission.setWindowFocused(module, fixture.observer, true)
    assertTrue(HomeTerminalAdmission.claim(owner, mac, revision, module, window) == null)
    assertFalse(HomeTerminalAdmission.reserve(owner, mac, revision, installed = true, module = module, window = window))
    assertTrue(HomeTerminalAdmission.reserve("fresh", mac, revision, installed = true, module = module, window = window))
    val opened = checkNotNull(HomeTerminalAdmission.claim("fresh", mac, revision, module, window))
    HomeTerminalAdmission.setWindowFocused(module, fixture.observer, false)
    assertTrue(HomeTerminalAdmission.isHeld(opened))
    HomeTerminalAdmission.setWindowFocused(module, fixture.observer, true)
    assertTrue(HomeTerminalAdmission.isLive(opened))
  }

  @Test
  fun onlyTheRegisteredDecorCanReserveAndClaimAcrossReplacement() {
    val module = Any()
    val firstWindow = Any()
    val firstObserver = Any()
    HomeTerminalAdmission.bindModule(module, resumed = true)
    assertFalse(HomeTerminalAdmission.reserve(owner, mac, revision, installed = true, module = module, window = firstWindow))
    HomeTerminalAdmission.observeWindow(module, firstWindow, firstObserver, focused = true)
    assertTrue(HomeTerminalAdmission.reserve(owner, mac, revision, installed = true, module = module, window = firstWindow))
    assertTrue(HomeTerminalAdmission.claim(owner, mac, revision, module, Any()) == null)
    HomeTerminalAdmission.forgetWindow(module, firstObserver)
    val replacement = Any()
    val replacementObserver = Any()
    HomeTerminalAdmission.observeWindow(module, replacement, replacementObserver, focused = true)
    assertTrue(HomeTerminalAdmission.claim(owner, mac, revision, module, replacement) == null)
    assertTrue(HomeTerminalAdmission.reserve("fresh", mac, revision, installed = true, module = module, window = replacement))
    // A late callback from the old decor can't retire this fresh owner.
    HomeTerminalAdmission.setWindowFocused(module, firstObserver, false)
    assertTrue(HomeTerminalAdmission.claim("fresh", mac, revision, module, firstWindow) == null)
    assertTrue(HomeTerminalAdmission.claim("fresh", mac, revision, module, replacement) != null)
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
