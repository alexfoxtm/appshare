package expo.modules.appsharenetwork

import android.os.Build
import com.facebook.react.bridge.ReactContext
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
 * - `signIn(requestId)`: native-owned interactive sign-in; JS names one opaque
 *   request id and gets only a safe phase or error (never the login URL).
 * - `cancelSignIn(requestId)`: synchronous, exactly that request.
 * - `getMacs()`: JSON `[{peer, macId, name}]`, safe IDs and labels only.
 * - `pairingState()`: JSON `{phase, error?}`.
 * - `isPairingAvailable()`, `scanAndPair(options)`: native pairing presentation;
 *   `scanAndPair` runs on the main queue and resolves once with a safe envelope.
 * - `cancelPairing(requestId)`: synchronous, exactly that scan, even before it opens.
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

  private fun networkOrNull(): NetworkRuntime? {
    if (!supported()) return null
    val context = appContext.reactContext ?: return null
    return NetworkRuntime.get(context)
  }

  override fun definition() = ModuleDefinition {
    Name("AppShareNetwork")

    Events("onPairingChanged")

    OnCreate {
      if (supported()) {
        NetworkRuntime.registerPairingModule(pairingOwner) { observable ->
          if (!destroyed) sendEvent("onPairingChanged", observable)
        }
        networkOrNull()?.restoreIfEnabled()
      }
    }

    OnActivityEntersForeground {
      if (!destroyed && supported() && NetworkRuntime.ownsPairingModule(pairingOwner)) {
        networkOrNull()?.restoreIfEnabled()
      }
    }

    AsyncFunction("call").Coroutine { request: String ->
      if (!supported()) Json.write(AndroidSupport.unsupportedReply())
      // Admit the operation on Expo's default modules queue. The logout wait
      // suspends only after the engine work is enqueued.
      else network().callEnvelope(request)
    }

    // Native-owned interactive sign-in: JS names one opaque request id and
    // gets only a safe phase or error. The login URL never crosses this
    // boundary; the driver opens the verified URL in the Android browser.
    AsyncFunction("signIn") { requestId: String, promise: Promise ->
      val runtime = networkOrNull()
      if (runtime == null) {
        promise.resolve(
          Json.write(
            PairingCodes.failureMap(if (supported()) "unavailable" else "unsupported-os"),
          ),
        )
      } else {
        runtime.signIn(requestId, pairingOwner, { !destroyed && NetworkRuntime.ownsPairingModule(pairingOwner) }, appContext.reactContext as? ReactContext) { reply ->
          promise.resolve(reply)
        }
      }
    }

    // Synchronous and request-scoped: a cancel that wins before admission is
    // remembered, and a late native handoff is discarded.
    Function("cancelSignIn") { requestId: String ->
      val runtime = networkOrNull()
      if (runtime != null) runtime.cancelSignIn(requestId)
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

    Function("cancelPairing") { requestId: String -> pairing.cancel(requestId) }

    View(AppSharePairingAnchorView::class) { Name("PairingAnchor") }

    Function("forgetPairing") { peer: String ->
      if (!supported()) Json.write(AndroidSupport.unsupportedReply()) else network().forgetPairing(peer)
    }

    Function("resetPairings") {
      if (!supported()) Json.write(AndroidSupport.unsupportedReply()) else network().resetPairings()
    }

    OnDestroy {
      destroyed = true
      if (supported()) {
        // Module loss ends its sign-in attempt before the pairing owner is dropped.
        NetworkRuntime.cancelPendingSignIn(pairingOwner)
        NetworkRuntime.unregisterPairingModule(pairingOwner)
      }
      pairing.destroy()
    }
  }
}
