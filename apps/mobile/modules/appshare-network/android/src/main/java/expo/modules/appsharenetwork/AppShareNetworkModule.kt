package expo.modules.appsharenetwork

import android.os.Build
import android.os.Handler
import android.os.Looper
import expo.modules.kotlin.Promise
import expo.modules.kotlin.functions.Coroutine
import expo.modules.kotlin.functions.Queues
import expo.modules.kotlin.modules.Module
import expo.modules.kotlin.modules.ModuleDefinition
import sill.protocol.Json

/**
 * `AppShareNetwork`: the embedded node and native pairing.
 *
 * Safe JavaScript surface only:
 * - `call(request)`: the engine management allowlist, as a JSON envelope.
 * - `getMacs()`: JSON `[{peer, macId, name}]`, safe IDs and labels only.
 * - `pairingState()`: JSON `{phase, error?}`.
 * - `isPairingAvailable()`, `scanAndPair(options)`: dormant native presentation.
 * - `forgetPairing(peer)`, `resetPairings()`.
 *
 * No Expo function takes a pairing URL or answers the comparison. The
 * native provider owns QR intake and comparison for one admitted attempt.
 *
 * Below API 30 (the pinned native client's floor) engine functions answer
 * `unsupported-os`, and the scanner reports unavailable before runtime access. The app's minSdk
 * stays 24.
 */
class AppShareNetworkModule : Module() {
  private val main = Handler(Looper.getMainLooper())
  private val pairingOwner = Any()
  private val pairing = AppSharePairingPresentation { context ->
    NetworkRuntime.scannerProvider(pairingOwner, context)
  }

  @Volatile private var destroyed = false

  private fun supported(): Boolean = AndroidSupport.isSupported(Build.VERSION.SDK_INT)

  private fun network(): NetworkRuntime {
    if (!supported()) throw IllegalStateException("unsupported-os")
    val context = appContext.reactContext
      ?: throw IllegalStateException("The Android context is unavailable.")
    return NetworkRuntime.get(context)
  }

  override fun definition() = ModuleDefinition {
    Name("AppShareNetwork")

    Events("onPairingChanged")

    OnCreate {
      if (supported()) NetworkRuntime.registerPairingModule(pairingOwner) { state ->
        val observable = PairingScanPolicy.observable(state)
        main.post {
          if (!destroyed && NetworkRuntime.ownsPairingModule(pairingOwner)) {
            sendEvent("onPairingChanged", observable)
          }
        }
      }
    }

    AsyncFunction("call").Coroutine { request: String ->
      if (!supported()) Json.write(AndroidSupport.unsupportedReply())
      // Admit the operation on Expo's default modules queue. The logout wait
      // suspends only after the engine work is enqueued.
      else network().callEnvelope(request)
    }

    Function("getMacs") {
      if (!supported()) Json.write(AndroidSupport.unsupportedReply()) else network().getMacsJson()
    }

    Function("pairingState") {
      if (!supported()) Json.write(AndroidSupport.unsupportedPairingState()) else network().pairingStateJson()
    }

    Function("isPairingAvailable") {
      pairing.available { appContext.reactContext } && NetworkRuntime.ownsPairingModule(pairingOwner)
    }

    AsyncFunction("scanAndPair") { options: Any?, promise: Promise ->
      pairing.present(appContext, options) { promise.resolve(it) }
    }.runOnQueue(Queues.MAIN)

    View(AppSharePairingAnchorView::class) { Name("PairingAnchor") }

    Function("forgetPairing") { peer: String ->
      if (!supported()) Json.write(AndroidSupport.unsupportedReply()) else network().forgetPairing(peer)
    }

    Function("resetPairings") {
      if (!supported()) Json.write(AndroidSupport.unsupportedReply()) else network().resetPairings()
    }

    OnDestroy {
      destroyed = true
      if (supported()) NetworkRuntime.unregisterPairingModule(pairingOwner)
      pairing.destroy()
    }
  }
}
