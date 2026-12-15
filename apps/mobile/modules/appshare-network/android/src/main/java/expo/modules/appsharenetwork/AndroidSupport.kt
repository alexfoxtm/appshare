package expo.modules.appsharenetwork

import sill.protocol.NetError

/**
 * Android API floor for the network bridge.
 *
 * The pinned native client requires API 30 (`sill-android` app `minSdk = 30`:
 * TLS 1.3 and ALPN on `SSLSocket`). This module also touches
 * `PackageInfo.signingInfo` (28) and `java.nio.file` (26), but a partial path
 * on 24-29 is not supported: below 30 the module answers `unsupported-os` and
 * never constructs its runtime or key store. The app's minSdk stays 24; this
 * module simply stays inert below 30.
 */
object AndroidSupport {
  const val MIN_SDK = 30
  private const val UNSUPPORTED_OS = "unsupported-os"

  fun isSupported(sdk: Int): Boolean = sdk >= MIN_SDK

  fun requireSupported(sdk: Int) {
    if (!isSupported(sdk)) throw NetError(UNSUPPORTED_OS)
  }

  fun unsupportedReply(): Map<String, Any?> =
    linkedMapOf("ok" to false, "error" to UNSUPPORTED_OS)

  fun unsupportedPairingState(): Map<String, Any?> =
    linkedMapOf("phase" to "idle", "error" to UNSUPPORTED_OS)
}
