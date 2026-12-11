package expo.modules.appsharenetwork

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The module's API floor: the pinned native client needs API 30, so 24-29
 * get an explicit `unsupported-os` answer and no runtime is constructed.
 * The app's own minSdk stays 24.
 */
class AndroidSupportTest {
  @Test
  fun api24Through29AreUnsupported() {
    for (sdk in 24..29) assertFalse("sdk $sdk", AndroidSupport.isSupported(sdk))
  }

  @Test
  fun api30IsTheFloor() {
    assertTrue(AndroidSupport.isSupported(30))
    assertTrue(AndroidSupport.isSupported(37))
  }

  @Test
  fun theUnsupportedRepliesAreSafe() {
    assertEquals("unsupported-os", AndroidSupport.unsupportedReply()["error"])
    assertEquals(false, AndroidSupport.unsupportedReply()["ok"])
    assertEquals("idle", AndroidSupport.unsupportedPairingState()["phase"])
    assertEquals("unsupported-os", AndroidSupport.unsupportedPairingState()["error"])
  }
}
