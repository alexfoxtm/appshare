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
  fun configurationChangesApplyWhileFocusedOrToReleaseATabletWidth() {
    assertTrue(T3OrientationPolicy.appliesOnConfigurationChange(focused = true, smallestScreenWidthDp = 411))
    assertFalse(T3OrientationPolicy.appliesOnConfigurationChange(focused = false, smallestScreenWidthDp = 411))
    // Unfolding outside Mirror: the portrait lock must not letterbox the inner screen.
    assertTrue(T3OrientationPolicy.appliesOnConfigurationChange(focused = false, smallestScreenWidthDp = 673))
  }
}
