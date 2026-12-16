package expo.modules.appsharenetwork

import expo.modules.appsharenetwork.PairingCameraAccess.Action
import org.junit.Assert.assertEquals
import org.junit.Test

class PairingCameraAccessTest {
  @Test fun grantedAlwaysWins() {
    assertEquals(Action.ALLOWED, PairingCameraAccess.action(granted = true, asked = false, rationale = false))
    assertEquals(Action.ALLOWED, PairingCameraAccess.action(granted = true, asked = true, rationale = true))
  }

  @Test fun firstUseAsks() {
    assertEquals(Action.REQUEST, PairingCameraAccess.action(granted = false, asked = false, rationale = false))
  }

  @Test fun denialWithRationaleAsksAgain() {
    assertEquals(Action.REQUEST, PairingCameraAccess.action(granted = false, asked = true, rationale = true))
  }

  @Test fun blockedDenialPointsAtSettings() {
    assertEquals(Action.SETTINGS, PairingCameraAccess.action(granted = false, asked = true, rationale = false))
  }
}
