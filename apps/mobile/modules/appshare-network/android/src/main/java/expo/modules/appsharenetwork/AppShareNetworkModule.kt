package expo.modules.appsharenetwork

import android.os.Handler
import android.os.Looper
import expo.modules.kotlin.modules.Module
import expo.modules.kotlin.modules.ModuleDefinition

/**
 * `AppShareNetwork`: the embedded node and native pairing.
 *
 * - `call(request)`: the engine management allowlist, as a JSON envelope.
 * - `getMacs()`: JSON `[{peer, macId, name}]`, safe IDs and labels only.
 * - `pairingState()`: JSON `{phase, code?, mac?, error?}` for the compare card.
 * - `acceptComparison()`, `declineComparison()`, `cancelPairing()`.
 * - `forgetPairing(peer)`, `resetPairings()`.
 *
 * QR intake is native-only: no Expo function takes a pairing URL. A native
 * scanner parses the code and calls
 * `NetworkRuntime.startNativePairing(invite, selectedPeer)` in-process.
 */
class AppShareNetworkModule : Module() {
  private val main = Handler(Looper.getMainLooper())
  private var networkRuntime: NetworkRuntime? = null

  private fun network(): NetworkRuntime = networkRuntime ?: run {
    val context = appContext.reactContext
      ?: throw IllegalStateException("The Android context is unavailable.")
    NetworkRuntime.get(context).also { network ->
      network.onPairingState = { state ->
        main.post { sendEvent("onPairingChanged", state.toMap()) }
      }
      networkRuntime = network
    }
  }

  override fun definition() = ModuleDefinition {
    Name("AppShareNetwork")

    Events("onPairingChanged")

    AsyncFunction("call") { request: String -> network().callEnvelope(request) }

    Function("getMacs") { network().getMacsJson() }

    Function("pairingState") { network().pairingStateJson() }

    Function("acceptComparison") { network().acceptComparison() }

    Function("declineComparison") { network().declineComparison() }

    Function("cancelPairing") { network().cancelPairing() }

    Function("forgetPairing") { peer: String -> network().forgetPairing(peer) }

    Function("resetPairings") { network().resetPairings() }

    OnDestroy { networkRuntime?.onPairingState = null }
  }
}
