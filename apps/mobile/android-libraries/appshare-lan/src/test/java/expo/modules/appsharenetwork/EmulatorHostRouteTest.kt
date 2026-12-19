package expo.modules.appsharenetwork

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import sill.protocol.RecognitionTag

class EmulatorHostRouteTest {
  private val foldFingerprint = "google/sdk_gphone64_arm64/emu64a:16/BE4B.251210.005/14574095:userdebug/dev-keys"
  private val galaxyFingerprint = "samsung/q8qsqw/q8q:15/UP1A.231005.007/S928USQS3AXK1:user/release-keys"

  // (a) A real device is refused even in a debug build.
  @Test
  fun realDeviceIsRefused() {
    assertFalse(EmulatorHostRoute.enabled(true, galaxyFingerprint, "qcom", ""))
  }

  // (b) A release build is refused even on an emulator.
  @Test
  fun releaseBuildIsRefused() {
    assertFalse(EmulatorHostRoute.enabled(false, foldFingerprint, "ranchu", "1"))
  }

  // (c) Debug on the emulator is the only accepted pair.
  @Test
  fun debugEmulatorIsAccepted() {
    assertTrue(EmulatorHostRoute.enabled(true, foldFingerprint, "ranchu", ""))
    assertTrue(EmulatorHostRoute.enabled(true, foldFingerprint, "ranchu", "1"))
    assertTrue(EmulatorHostRoute.enabled(true, "generic/sdk/generic:16/x/y:userdebug/test-keys", "goldfish", ""))
    assertTrue(EmulatorHostRoute.enabled(true, "other/product/device:16/x/y:userdebug/test-keys", "other", "1"))
  }

  @Test
  fun routeParsesPortNameAndTxt() {
    val route = EmulatorHostRoute.parse(
      """
      # refreshed by emu-pair.sh
      port=51195
      name=AppShare on Mac Studio
      r=1-QhaEhEsLmayfLs
      p=1
      """.trimIndent(),
    )
    assertEquals(51195, route?.port)
    assertEquals("AppShare on Mac Studio", route?.name)
    assertEquals(mapOf("r" to "1-QhaEhEsLmayfLs", "p" to "1"), route?.txt)
  }

  @Test
  fun routeWithoutPortIsRefused() {
    assertNull(EmulatorHostRoute.parse("name=Mac\nr=1-QhaEhEsLmayfLs"))
    assertNull(EmulatorHostRoute.parse("port=0"))
    assertNull(EmulatorHostRoute.parse("port=70000"))
    assertNull(EmulatorHostRoute.parse("port=abc"))
  }

  // (d) The TXT tag still has to match the saved record exactly.
  @Test
  fun txtTagStillMatchesSavedRecord() {
    val key = ByteArray(32) { 0x42 }
    val tag = RecognitionTag.make(key, byteArrayOf(1, 2, 3, 4, 5, 6))
    val route = EmulatorHostRoute.parse("port=51195\nr=$tag\np=1")!!
    val pin = ByteArray(32) { 0x24 }
    val saved = LanOwner(
      macID = sill.protocol.MacId.make(pin), name = "Mac Studio",
      fingerprint = pin, recognitionKey = key, nodeID = "node-a",
    )
    assertEquals(saved.macID, LanDiscoverySeam.matchSaved(route.txt.getValue("r"), listOf(saved))?.macID)
    assertNull(LanDiscoverySeam.matchSaved("AAAAAAAAAAAAAAAA", listOf(saved)))
  }

  // Saved-Mac Mirror / Terminal / Files (enrolling = false) gets the host
  // route only for a tag that matches a current saved owner.
  @Test
  fun savedMacHostRouteOnlyAcceptsMatchingTag() {
    val key = ByteArray(32) { 0x42 }
    val tag = RecognitionTag.make(key, byteArrayOf(1, 2, 3, 4, 5, 6))
    val pin = ByteArray(32) { 0x24 }
    val saved = LanOwner(
      macID = sill.protocol.MacId.make(pin), name = "Mac Studio",
      fingerprint = pin, recognitionKey = key, nodeID = "node-a",
    )
    assertTrue(EnrollmentPolicy.hostRouteAccepted(enrolling = true, tag = tag, saved = emptyList()))
    assertTrue(EnrollmentPolicy.hostRouteAccepted(enrolling = false, tag = tag, saved = listOf(saved)))
    assertFalse(EnrollmentPolicy.hostRouteAccepted(enrolling = false, tag = "AAAAAAAAAAAAAAAA", saved = listOf(saved)))
    assertFalse(EnrollmentPolicy.hostRouteAccepted(enrolling = false, tag = tag, saved = emptyList()))
  }
}
