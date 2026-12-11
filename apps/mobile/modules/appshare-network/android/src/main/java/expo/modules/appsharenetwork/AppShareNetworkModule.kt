package expo.modules.appsharenetwork

import expo.modules.kotlin.modules.Module
import expo.modules.kotlin.modules.ModuleDefinition

/**
 * `AppShareNetwork`: the embedded node and native pairing.
 *
 * - `call(request)`: the engine management allowlist, as a JSON envelope.
 * - `pair(pairingUrl)`: redeems a scanned QR in-process and returns the
 *   Mac's public identity only.
 * - `getMacs()`: the saved Macs' ids and labels, nothing secret.
 */
class AppShareNetworkModule : Module() {
  private val network: NetworkRuntime by lazy {
    val context = appContext.reactContext
      ?: throw IllegalStateException("The Android context is unavailable.")
    NetworkRuntime.get(context)
  }

  override fun definition() = ModuleDefinition {
    Name("AppShareNetwork")

    AsyncFunction("call") { request: String -> network.callEnvelope(request) }

    AsyncFunction("pair") { pairingUrl: String -> network.pairEnvelope(pairingUrl) }

    AsyncFunction("getMacs") { network.macs() }
  }
}
