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
  fun refusesInvalidUninstalledAndLateOwners() {
    assertFalse(HomeTerminalAdmission.reserve(owner, mac, revision, installed = false))
    assertFalse(HomeTerminalAdmission.reserve("bad owner!", mac, revision, installed = true))
    assertFalse(HomeTerminalAdmission.reserve(owner, "not-a-mac-id", revision, installed = true))
    assertFalse(HomeTerminalAdmission.reserve(owner, mac, "", installed = true))
    assertFalse(HomeTerminalAdmission.take(owner, mac, revision))
  }
}
