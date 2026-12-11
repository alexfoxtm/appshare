package expo.modules.appsharenetwork

/**
 * Where this app may look for a device key.
 *
 * AndroidKeyStore entries are scoped by Android to the installing app's UID:
 * another package's alias cannot be read even with the same string, and an
 * uninstall deletes the entries. Key continuity across an upgrade therefore
 * only holds inside one package's own namespace when the signing identity is
 * unchanged. The policy below decides intent:
 *
 * - Production `dev.appshare.android` reuses the native app's alias.
 * - The genuine same-app debug package `dev.appshare.android.debug` reuses
 *   the same alias string inside its own namespace only when it is signed by
 *   the saved 0.6.2 (318) debug signer; that is an in-place upgrade of the
 *   debug install, not a bridge between the two installs.
 * - Any other preview or development package is isolated and pairs fresh.
 *
 * There is no fallback to a private key in plain preferences and no saved-Mac
 * migration.
 */
object DeviceIdentityPolicy {
  const val NATIVE_PACKAGE = "dev.appshare.android"
  const val NATIVE_DEBUG_PACKAGE = "dev.appshare.android.debug"

  /** The saved signer of the 0.6.2 (318) Android debug install. */
  const val SIGNER_318 = "179ea8d4f15f09f0d591fa2702026f8f85282e6ad19bffaece759de38fa17a88"

  const val NATIVE_ALIAS = "dev.appshare.android.device-key"
  const val FORK_ALIAS = "dev.appshare.network.device-key"

  fun aliasFor(packageName: String, signerSha256: String?): String =
    if (usesNativeAlias(packageName, signerSha256)) NATIVE_ALIAS else FORK_ALIAS

  fun usesNativeAlias(packageName: String, signerSha256: String?): Boolean =
    packageName == NATIVE_PACKAGE ||
      (packageName == NATIVE_DEBUG_PACKAGE && signerSha256 == SIGNER_318)
}
