package expo.modules.appsharenetwork

import android.content.Context

/** Home owns app startup and the pairing store. Network supplies the transport and the scanner. */
object AppShareHomeTransport {
  fun pairedFallback(context: Context): HomePairedFallback =
    NetworkRuntime.get(context).pairedFallback()

  /** Captured when Forget starts; calling it ends the pairing that ran then. Never blocks. */
  fun captureNetworkPairing(): () -> Unit = NetworkRuntime.capturePairing()
}
