package expo.modules.t3nativecontrols

/**
 * Mirror owns rotation while focused. Tablet widths keep rotating as before. Outside Mirror a
 * configuration change only releases the lock: folding to a phone width never forces portrait
 * mid-use, but unfolding to a tablet width drops it, or the inner screen would be letterboxed.
 * onResume does the one evaluation that also restores portrait after leaving.
 *
 * A split-screen or freeform window is shaped by the person, not the device, so it is never
 * asked to rotate: the request is ignored there at best, and can relaunch or letterbox the
 * window at worst. Multi-window always releases to FULL_USER.
 */
object T3OrientationPolicy {
  const val TABLET_MIN_WIDTH_DP = 600

  enum class Target { FULL_USER, PORTRAIT }

  fun target(
    focused: Boolean,
    smallestScreenWidthDp: Int,
    inMultiWindow: Boolean = false,
  ): Target =
    if (inMultiWindow || focused || smallestScreenWidthDp >= TABLET_MIN_WIDTH_DP) {
      Target.FULL_USER
    } else {
      Target.PORTRAIT
    }

  fun appliesOnConfigurationChange(
    focused: Boolean,
    smallestScreenWidthDp: Int,
    inMultiWindow: Boolean = false,
  ): Boolean = inMultiWindow || focused || smallestScreenWidthDp >= TABLET_MIN_WIDTH_DP
}
