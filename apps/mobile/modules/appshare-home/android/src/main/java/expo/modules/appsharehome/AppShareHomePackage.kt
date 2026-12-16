package expo.modules.appsharehome

import android.app.Application
import android.content.Context
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.os.Build
import expo.modules.appsharenetwork.LanInputs
import expo.modules.appsharenetwork.NetworkPairingHome
import expo.modules.appsharenetwork.AppShareHomeTransport
import expo.modules.appsharenetwork.startHomeComposition
import expo.modules.core.interfaces.ApplicationLifecycleListener
import expo.modules.core.interfaces.Package

class AppShareHomePackage : Package {
  override fun createApplicationLifecycleListeners(context: Context) =
    listOf(object : ApplicationLifecycleListener {
      override fun onCreate(application: Application) {
        if (Build.VERSION.SDK_INT < 34 || application.packageName != "dev.appshare.android.debug") return
        val info = application.packageManager.getApplicationInfo(application.packageName, PackageManager.GET_META_DATA)
        if (info.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0 ||
          info.metaData?.getBoolean("AppShareHomePairingEnabled", false) != true) return
        val store = HomePairingStore(application)
        if (!installed.compareAndSet(null, store)) return
        NetworkPairingHome.register(HomeNetworkPairing(store))
        startHomeComposition(application) {
          LanInputs(store, store::identityIfPresent, AppShareHomeTransport.pairedFallback(application))
        }
      }
    })

  internal companion object {
    val installed = java.util.concurrent.atomic.AtomicReference<HomePairingStore?>()
  }
}
