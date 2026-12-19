package expo.modules.appsharenetwork

import android.app.Application
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.nsd.NsdManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import expo.modules.appsharemirror.MirrorHomeRouteSource
import expo.modules.appsharemirror.MirrorSessionStore
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import sill.protocol.DeviceIdentity

class LanInputs(
  internal val owners: LanOwnerSource,
  internal val identityIfPresent: () -> DeviceIdentity?,
  fallback: HomePairedFallback? = null,
) {
  internal val fallback = fallback
}

fun startHomeComposition(application: Application, resolveInputs: () -> LanInputs?) {
  HomeMirrorComposer.start(application, resolveInputs)
}

private object HomeMirrorComposer {
  private const val LIVE_META_DATA = "AppShareMirrorLiveEnabled"
  private const val SETTLE_TIMEOUT_MILLIS = 2_000L
  private val processScope by lazy { CoroutineScope(SupervisorJob() + Dispatchers.Default) }

  fun start(application: Application, resolveInputs: () -> LanInputs?) {
    if (!AndroidLanBrowse.supportsAttribution(Build.VERSION.SDK_INT) || !isLiveEnabled(application)) return
    val claim = MirrorSessionStore.beginHomeComposition() ?: return
    composeHomeSource(processScope, SETTLE_TIMEOUT_MILLIS, install = { source ->
      if (!claim.install(source)) Log.w("AppShareHomeMirror", "Home source installation declined.")
    }, decline = claim::decline) {
      HomeMirrorRoute.prepare(Build.VERSION.SDK_INT) {
        val inputs = resolveInputs() ?: return@prepare null
        val connectivity = application.getSystemService(ConnectivityManager::class.java) ?: return@prepare null
        val nsd = application.getSystemService(NsdManager::class.java) ?: return@prepare null
        HomeMirrorRoute(
          connectivity, nsd, Handler(Looper.getMainLooper()), inputs.owners, inputs.identityIfPresent,
          inputs.fallback, hostRoute = { EmulatorHostRoute.read(application) },
        )
      }
    }
  }

  @Suppress("DEPRECATION") // This overload also works outside the Home API range.
  private fun isLiveEnabled(application: Application): Boolean = try {
    val info = application.packageManager.getApplicationInfo(application.packageName, PackageManager.GET_META_DATA)
    info.metaData?.getBoolean(LIVE_META_DATA, false) == true
  } catch (_: Exception) {
    false
  }
}

internal fun composeHomeSource(
  scope: CoroutineScope,
  timeoutMillis: Long,
  install: (MirrorHomeRouteSource) -> Unit,
  decline: () -> Unit,
  prepare: suspend () -> HomeMirrorRoute?,
) = scope.launch(start = CoroutineStart.UNDISPATCHED) {
  val deadline = System.nanoTime() + timeoutMillis * 1_000_000
  val worker = async(start = CoroutineStart.LAZY) {
    try {
      prepare()
    } catch (cancelled: CancellationException) {
      throw cancelled
    } catch (_: Exception) {
      null
    } catch (_: NoClassDefFoundError) {
      null
    } catch (_: UnsatisfiedLinkError) {
      null
    }
  }
  var installed = false
  try {
    // Bound the wait independently of the preparation worker. Storage I/O may finish after cancellation.
    val route = withTimeoutOrNull(timeoutMillis) { worker.await() } ?: return@launch
    ensureActive()
    if (deadline - System.nanoTime() <= 0) return@launch
    install(route.forMirror())
    installed = true
  } finally {
    if (!installed) decline()
    worker.cancel()
  }
}

private fun HomeMirrorRoute.forMirror() = object : MirrorHomeRouteSource {
  override val requiresRevision get() = this@forMirror.requiresRevision

  /**
   * A transport loss retries only while the exact saved row and revision are
   * still current. The retry dials LAN first, and the overlay fallback alone
   * decides whether its engine runs. A stale true costs at most one bounded
   * attempt.
   */
  override fun canRetry(macId: String, revision: String?): Boolean = this@forMirror.canRetry(macId, revision)

  override fun captureTicket(macId: String, revision: String?, deadlineNanos: Long, isCurrent: () -> Boolean): MirrorHomeRouteSource.Ticket {
    val captured = mapHomeReason { this@forMirror.captureTicket(macId, deadlineNanos, revision, isCurrent) }
    return object : MirrorHomeRouteSource.Ticket {
      override fun cancel() = captured.cancel()
      override fun observeRevocation(retire: () -> Unit) = captured.observeRevocation(retire)
      override fun removed() = captured.removed()
      override fun open(): MirrorHomeRouteSource.Link {
        val link = mapHomeReason { captured.open() }
        return object : MirrorHomeRouteSource.Link {
          override fun socketIfCurrent() = link.socketIfCurrent()
          override fun close() = mapHomeReason { link.close() }
        }
      }
    }
  }
}

private inline fun <T> mapHomeReason(operation: () -> T): T = try {
  operation()
} catch (failure: HomeMirrorRoute.OpenError) {
  val reason = when (failure.reason) {
    HomeMirrorRoute.OpenError.Reason.UNAVAILABLE -> MirrorHomeRouteSource.Reason.UNAVAILABLE
    HomeMirrorRoute.OpenError.Reason.AMBIGUOUS -> MirrorHomeRouteSource.Reason.AMBIGUOUS
    HomeMirrorRoute.OpenError.Reason.AUTHENTICATION_UNAVAILABLE -> MirrorHomeRouteSource.Reason.AUTHENTICATION_UNAVAILABLE
    HomeMirrorRoute.OpenError.Reason.CANCELLED -> MirrorHomeRouteSource.Reason.CANCELLED
    HomeMirrorRoute.OpenError.Reason.TIMEOUT -> MirrorHomeRouteSource.Reason.TIMEOUT
  }
  throw MirrorHomeRouteSource.OpenError(reason)
}
