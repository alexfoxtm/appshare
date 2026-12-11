package expo.modules.appsharenetwork

import android.os.Build
import android.os.Handler
import android.os.Looper
import expo.modules.kotlin.functions.Coroutine
import expo.modules.kotlin.modules.Module
import expo.modules.kotlin.modules.ModuleDefinition
import sill.protocol.Json

/**
 * `AppShareNetwork`: the embedded node and native pairing.
 *
 * Safe JavaScript surface only:
 * - `call(request)`: the engine management allowlist, as a JSON envelope.
 * - `getMacs()`: JSON `[{peer, macId, name}]`, safe IDs and labels only.
 * - `pairingState()`: JSON `{phase, code?, mac?, error?, attempt?}`.
 * - `forgetPairing(peer)`, `resetPairings()`.
 *
 * No Expo function takes a pairing URL or answers the comparison. The future
 * native scanner/confirmation screen owns both: it parses the QR and calls
 * `NetworkRuntime.startNativePairing`, then `acceptComparison`,
 * `declineComparison` or `cancelPairing` with the displayed attempt id.
 *
 * Below API 30 (the pinned native client's floor) every function answers
 * `unsupported-os` and the runtime is never constructed. The app's minSdk
 * stays 24.
 */
class AppShareNetworkModule : Module() {
  private val main = Handler(Looper.getMainLooper())
  private var networkRuntime: NetworkRuntime? = null

  private fun supported(): Boolean = AndroidSupport.isSupported(Build.VERSION.SDK_INT)

  private fun network(): NetworkRuntime {
    if (!supported()) throw IllegalStateException("unsupported-os")
    return networkRuntime ?: run {
      val context = appContext.reactContext
        ?: throw IllegalStateException("The Android context is unavailable.")
      NetworkRuntime.get(context).also { network ->
        network.onPairingState = { state ->
          main.post { sendEvent("onPairingChanged", state.toMap()) }
        }
        networkRuntime = network
      }
    }
  }

  override fun definition() = ModuleDefinition {
    Name("AppShareNetwork")

    Events("onPairingChanged")

    AsyncFunction("call").Coroutine { request: String ->
      if (!supported()) Json.write(AndroidSupport.unsupportedReply())
      // callEnvelope owns the bounded logout wait's IO dispatch, so this
      // coroutine never occupies Expo's shared async-function queue with it.
      else network().callEnvelope(request)
    }

    Function("getMacs") {
      if (!supported()) Json.write(AndroidSupport.unsupportedReply()) else network().getMacsJson()
    }

    Function("pairingState") {
      if (!supported()) Json.write(AndroidSupport.unsupportedPairingState()) else network().pairingStateJson()
    }

    Function("forgetPairing") { peer: String ->
      if (!supported()) Json.write(AndroidSupport.unsupportedReply()) else network().forgetPairing(peer)
    }

    Function("resetPairings") {
      if (!supported()) Json.write(AndroidSupport.unsupportedReply()) else network().resetPairings()
    }

    OnDestroy { networkRuntime?.onPairingState = null }
  }
}
