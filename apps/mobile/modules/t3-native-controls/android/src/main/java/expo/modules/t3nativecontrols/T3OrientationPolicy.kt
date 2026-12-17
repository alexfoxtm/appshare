package expo.modules.t3nativecontrols

/**
 * Mirror owns rotation while focused. Tablet widths keep rotating as before, and a
 * configuration change only re-evaluates while Mirror is focused so a fold elsewhere cannot
 * rotate the app; onResume does the one evaluation that also restores portrait after leaving.
 */
object T3OrientationPolicy {
  const val TABLET_MIN_WIDTH_DP = 600

  enum class Target { FULL_USER, PORTRAIT }

  fun target(focused: Boolean, smallestScreenWidthDp: Int): Target =
    if (focused || smallestScreenWidthDp >= TABLET_MIN_WIDTH_DP) Target.FULL_USER else Target.PORTRAIT

  fun appliesOnConfigurationChange(focused: Boolean): Boolean = focused
}
