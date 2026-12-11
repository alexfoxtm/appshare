package expo.modules.appsharenetwork

/**
 * Where this app may look for a device key.
 *
 * AndroidKeyStore entries are already scoped by Android to the installing
 * app's UID and signing identity: another app's alias cannot be read even
 * with the same string. The package check below only decides intent: an
 * install that really is the native AppShare app (`dev.appshare.android`)
 * reuses its alias so Macs that already trust the key keep trusting it.
 * Any other identity gets its own alias and pairs fresh. There is no
 * fallback to a private key in plain preferences.
 */
object DeviceIdentityPolicy {
  const val NATIVE_PACKAGE = "dev.appshare.android"
  const val NATIVE_ALIAS = "dev.appshare.android.device-key"
  const val FORK_ALIAS = "dev.appshare.network.device-key"

  /** This app's own private preferences; the native app's `sill` file is never read. */
  const val PREFS = "appshare-network"

  fun aliasFor(packageName: String): String =
    if (packageName == NATIVE_PACKAGE) NATIVE_ALIAS else FORK_ALIAS

  fun reusesNativeIdentity(packageName: String): Boolean = packageName == NATIVE_PACKAGE
}
