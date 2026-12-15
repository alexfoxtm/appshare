package expo.modules.appsharenetwork

import android.content.Context

/** Home owns app startup and the pairing store. Network supplies an optional transport only. */
object AppShareHomeTransport {
  fun pairedFallback(context: Context): HomePairedFallback =
    NetworkRuntime.get(context).pairedFallback()
}
