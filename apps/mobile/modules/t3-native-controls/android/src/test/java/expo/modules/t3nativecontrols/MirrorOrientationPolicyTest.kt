package expo.modules.t3nativecontrols

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MirrorOrientationPolicyTest {
  @Test
  fun focusedPhoneRotatesFreely() {
    assertEquals(
      T3OrientationPolicy.Target.FULL_USER,
      T3OrientationPolicy.target(focused = true, smallestScreenWidthDp = 411),
    )
  }

  @Test
  fun unfocusedPhoneStaysPortrait() {
    assertEquals(
      T3OrientationPolicy.Target.PORTRAIT,
      T3OrientationPolicy.target(focused = false, smallestScreenWidthDp = 411),
    )
  }

  @Test
  fun focusedTabletRotatesFreely() {
    assertEquals(
      T3OrientationPolicy.Target.FULL_USER,
      T3OrientationPolicy.target(focused = true, smallestScreenWidthDp = 800),
    )
  }

  @Test
  fun unfocusedTabletKeepsRotating() {
    assertEquals(
      T3OrientationPolicy.Target.FULL_USER,
      T3OrientationPolicy.target(focused = false, smallestScreenWidthDp = 800),
    )
  }

  @Test
  fun tabletThresholdStartsAtSixHundredDp() {
    assertEquals(
      T3OrientationPolicy.Target.PORTRAIT,
      T3OrientationPolicy.target(focused = false, smallestScreenWidthDp = 599),
    )
    assertEquals(
      T3OrientationPolicy.Target.FULL_USER,
      T3OrientationPolicy.target(focused = false, smallestScreenWidthDp = 600),
    )
  }

  @Test
  fun configurationChangesApplyOnlyWhileFocused() {
    assertTrue(T3OrientationPolicy.appliesOnConfigurationChange(focused = true))
    assertFalse(T3OrientationPolicy.appliesOnConfigurationChange(focused = false))
  }
}
