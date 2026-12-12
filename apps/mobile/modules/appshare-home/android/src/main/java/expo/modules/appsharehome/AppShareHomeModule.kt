package expo.modules.appsharehome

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
        val cancelPrevious = withContext(Dispatchers.Main) { HomePresentation.captureForget(this@AppShareHomeModule) }
        withContext(Dispatchers.IO) { store()?.forget(id, revision, cancelPrevious) ?: "storage-failure" }
      }
      mapOf("status" to status)
    }
  }
}
