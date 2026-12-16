package expo.modules.appsharehome

/**
 * The failure reported when the two-minute choose window closes. An empty
 * discovery result is the only case that means no Mac was found: once a Mac
 * was visible, the window expired instead of discovery coming up empty.
 *
 * The window geometry this screen used to own now lives in the shared
 * `appshare-network` module (`pairingLayout`), beside the second Android
 * pairing screen that uses it.
 */
internal fun chooseWindowFailure(uncertain: Boolean, selected: Boolean, candidates: Int): String = when {
  uncertain -> "unconfirmed"
  selected || candidates > 0 -> "expired"
  else -> "none"
}
