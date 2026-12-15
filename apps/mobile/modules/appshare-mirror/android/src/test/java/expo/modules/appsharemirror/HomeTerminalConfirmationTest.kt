package expo.modules.appsharemirror

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Offline vectors for the owned confirmation hold. No view, dialog, ticket or
 * device is involved.
 */
class HomeTerminalConfirmationTest {
  @Test
  fun nothingIsHeldBeforeAnOpening() {
    assertFalse(HomeTerminalConfirmation().held)
  }

  @Test
  fun theOpeningThatTookTheHoldEndsIt() {
    val confirmation = HomeTerminalConfirmation()
    confirmation.hold(1)
    assertTrue(confirmation.held)
    confirmation.release(1)
    assertFalse(confirmation.held)
  }

  @Test
  fun aLateReleaseFromAnOlderOpeningNeverClearsANewerHold() {
    val confirmation = HomeTerminalConfirmation()
    confirmation.hold(1)
    // A second dialog opened before the first callback arrived.
    confirmation.hold(2)
    confirmation.release(1)
    assertTrue("the older release must not clear the newer hold", confirmation.held)
    confirmation.release(2)
    assertFalse(confirmation.held)
  }

  @Test
  fun clearEndsWhateverIsHeld() {
    val confirmation = HomeTerminalConfirmation()
    confirmation.hold(7)
    confirmation.clear()
    assertFalse(confirmation.held)
    // A late release after teardown is harmless.
    confirmation.release(7)
    assertFalse(confirmation.held)
  }
}
