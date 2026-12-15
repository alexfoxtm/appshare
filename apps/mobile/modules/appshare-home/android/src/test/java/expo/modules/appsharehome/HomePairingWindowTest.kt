package expo.modules.appsharehome

import org.junit.Assert.assertEquals
import org.junit.Test

class HomePairingWindowTest {
  @Test fun emptyDiscoveryIsNone() {
    assertEquals("none", chooseWindowFailure(uncertain = false, selected = false, candidates = 0))
  }

  @Test fun visibleCandidatesAreExpiredNotNone() {
    assertEquals("expired", chooseWindowFailure(uncertain = false, selected = false, candidates = 2))
  }

  @Test fun chosenMacWithoutScanIsExpired() {
    assertEquals("expired", chooseWindowFailure(uncertain = false, selected = true, candidates = 1))
  }

  @Test fun uncertainAttemptWins() {
    assertEquals("unconfirmed", chooseWindowFailure(uncertain = true, selected = true, candidates = 1))
  }
}
