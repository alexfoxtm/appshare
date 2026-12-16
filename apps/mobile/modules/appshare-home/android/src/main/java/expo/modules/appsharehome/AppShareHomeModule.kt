package expo.modules.appsharehome

import com.facebook.react.bridge.ReactContext
import com.facebook.react.common.LifecycleState
import expo.modules.appsharenetwork.AppShareHomeTransport
import expo.modules.appsharenetwork.LanEnrollment
import expo.modules.kotlin.Promise
import expo.modules.kotlin.functions.Coroutine
import expo.modules.kotlin.functions.Queues
import expo.modules.kotlin.modules.Module
import expo.modules.kotlin.modules.ModuleDefinition
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

internal class HomeRequests {
  private val cancelled = HashSet<String>()
  @Synchronized fun cancel(id: String) { cancelled.add(id) }
  @Synchronized fun isCancelled(id: String) = id in cancelled
  @Synchronized fun launch(id: String, present: () -> Unit): Boolean {
    if (id in cancelled) return false
    present()
    return true
  }
}

class AppShareHomeModule : Module() {
  internal val requests = HomeRequests()

  private fun store() = AppShareHomePackage.installed.get()?.takeIf { HomePresentation.owns(this) }

  override fun definition() = ModuleDefinition {
    Name("AppShareHome")
    OnCreate { HomePresentation.register(this@AppShareHomeModule) }
    OnDestroy { HomePresentation.destroy(this@AppShareHomeModule) }

    View(HomePairingAnchor::class) { Name("PairingAnchor") }

    Function("isHomePairingAvailable") { store() != null }

    Function("localNetworkAccess") {
      try {
        // The pairing sheet can own window focus in a dialog above the resumed host.
        val react = appContext.reactContext as? ReactContext
        val activity = appContext.currentActivity
        if (react == null || activity == null || activity.isFinishing || activity.isDestroyed ||
          react.lifecycleState != LifecycleState.RESUMED || store() == null) "unknown"
        else LanEnrollment.localNetworkAccess(react).takeIf {
          react.lifecycleState == LifecycleState.RESUMED && appContext.currentActivity === activity && store() != null
        } ?: "unknown"
      } catch (_: Exception) {
        "unknown"
      }
    }

    AsyncFunction("presentHomePairing") { input: Any?, promise: Promise ->
      if (store() == null) promise.resolve(failed("unavailable"))
      else HomePresentation.present(this@AppShareHomeModule, appContext, input, promise)
    }.runOnQueue(Queues.MAIN)

    Function("cancelHomePairing") { requestId: String ->
      if (token.matches(requestId)) {
        // A synchronous blur may precede the MAIN-queued presentation.
        requests.cancel(requestId)
        HomePresentation.cancel(this@AppShareHomeModule, requestId)
      }
    }

    AsyncFunction("listHomeMacs").Coroutine { ->
      withContext(Dispatchers.IO) { store()?.snapshot() ?: mapOf("status" to "unavailable") }
    }

    AsyncFunction("forgetHomeMac").Coroutine { id: String, revision: String ->
      val status = if (!id.matches(Regex("[0-9A-HJKMNP-TV-Z]{16}")) || !token.matches(revision)) "stale"
      else {
        val endNetwork = AppShareHomeTransport.captureNetworkPairing()
        val cancelPrevious = withContext(Dispatchers.Main) { HomePresentation.captureForget(this@AppShareHomeModule) }
        withContext(Dispatchers.IO) {
          store()?.forget(id, revision) { cancelPrevious().also { if (it) endNetwork() } } ?: "storage-failure"
        }
      }
      mapOf("status" to status)
    }
  }
}
