package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** Input mode gating: Direct Touch is always there, Touchpad only under a live full-display grant. */
class MirrorInputModeTest {
  @Test
  fun directTouchIsTheDefaultAndTheOnlyViewOnlyMode() {
    assertEquals(MirrorInputMode.DIRECT_TOUCH, MirrorInputMode.effective(null, false, false))
    assertEquals(MirrorInputMode.DIRECT_TOUCH, MirrorInputMode.effective("touchpad", false, false))
    assertEquals(listOf(MirrorInputMode.DIRECT_TOUCH), MirrorInputMode.available(false, false))
  }

  @Test
  fun touchpadNeedsAnArmedFullDisplayGrant() {
    assertEquals(listOf("directTouch", "touchpad"), MirrorInputMode.available(true, false))
    assertEquals(MirrorInputMode.TOUCHPAD, MirrorInputMode.effective("touchpad", true, false))
  }

  @Test
  fun aSingleWindowAdmitsNoContinuousMovement() {
    assertEquals(listOf(MirrorInputMode.DIRECT_TOUCH), MirrorInputMode.available(true, true))
    assertEquals(MirrorInputMode.DIRECT_TOUCH, MirrorInputMode.effective("touchpad", true, true))
  }

  @Test
  fun unknownNamesFallBackToDirectTouch() {
    assertEquals(MirrorInputMode.DIRECT_TOUCH, MirrorInputMode.parse("relative"))
    assertEquals(MirrorInputMode.DIRECT_TOUCH, MirrorInputMode.parse(null))
    assertEquals(MirrorInputMode.TOUCHPAD, MirrorInputMode.parse("touchpad"))
  }

  @Test
  fun snapshotReportsTheEffectiveModeAndTheAsk() {
    val unavailable = MirrorInputMode.snapshot("touchpad", armed = false, singleWindow = false)
    assertEquals("directTouch", unavailable["mode"])
    assertEquals("touchpad", unavailable["requested"])
    assertEquals(listOf("directTouch"), unavailable["available"])

    val available = MirrorInputMode.snapshot("touchpad", armed = true, singleWindow = false)
    assertEquals("touchpad", available["mode"])
    assertEquals(listOf("directTouch", "touchpad"), available["available"])
  }

  @Test
  fun selectingAModeNeverMintsAControlLease() {
    // The gate is a pure function: it returns names, never a lease or scope.
    val snapshot = MirrorInputMode.snapshot("touchpad", armed = true, singleWindow = false)
    assertEquals(setOf("mode", "requested", "available"), snapshot.keys)
    assertTrue(snapshot["available"] is List<*>)
  }
}
