package expo.modules.appsharenetwork

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.View
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import expo.modules.kotlin.AppContext
import expo.modules.kotlin.views.ExpoView
import java.lang.ref.WeakReference
import java.util.UUID

/** AppShareHome's anchor extends this one, so the sheet's single anchor serves both pairings. */
open class AppSharePairingAnchorView(context: Context, appContext: AppContext) : ExpoView(context, appContext) {
  internal var retireMount: (() -> Unit)? = null

  init {
    isFocusable = false
    importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
  }

  override fun setTag(tag: Any?) {
    val previous = this.tag
    super.setTag(tag)
    if (previous != tag) retireMount?.invoke()
  }

  override fun onDetachedFromWindow() {
    retireMount?.invoke()
    super.onDetachedFromWindow()
  }
}

internal object PairingActivityGate {
  private const val ENABLED = "dev.appshare.pairing.enabled"

  @Suppress("DEPRECATION")
  fun error(context: () -> Context?): String? = PairingScanPolicy.gate(
    sdk = Build.VERSION.SDK_INT,
    enabled = {
      val app = context()
      app != null && app.packageManager.getApplicationInfo(app.packageName, PackageManager.GET_META_DATA)
        .metaData?.getBoolean(ENABLED, false) == true
    },
    savesMacs = { NetworkPairingHome.current != null },
    cameraDeclared = {
      val app = context()
      app != null && app.packageManager.getPackageInfo(app.packageName, PackageManager.GET_PERMISSIONS)
        .requestedPermissions?.contains(Manifest.permission.CAMERA) == true
    },
    hasCamera = { context()?.packageManager?.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY) == true },
  )
}

internal class AppSharePairingPresentation(
  private val provider: (Context) -> PairingScanProvider,
) {
  // Expo enters present on the main queue. Activity and view callbacks use the same queue.
  private val main = Handler(Looper.getMainLooper())
  private val requests = PairingRequests()
  @Volatile private var destroyed = false

  fun available(context: () -> Context?): Boolean = gateError(context) == null && !destroyed

  fun present(app: AppContext, raw: Any?, resolve: (String) -> Unit) {
    fun refuse(code: String) = resolve(PairingScanPolicy.failure(code))

    gateError { app.reactContext }?.let { return refuse(it) }
    if (destroyed) return refuse("pairing-unavailable")
    val options = PairingScanPolicy.options(raw) ?: return refuse("invalid-request")
    val tag = options.tag ?: return refuse("anchor-required")
    val token = options.mountToken ?: return refuse("anchor-unavailable")
    val caller = app.currentActivity ?: return refuse("not-presentable")
    val lifecycle = (caller as? LifecycleOwner)?.lifecycle
    if (caller.isFinishing || caller.isDestroyed || lifecycle?.currentState != Lifecycle.State.RESUMED) {
      return refuse("not-presentable")
    }
    val anchor = try {
      app.findView<View>(tag) as? AppSharePairingAnchorView
    } catch (_: Exception) {
      null
    } ?: return refuse("anchor-unavailable")
    if (!anchor.belongsTo(caller, tag, token)) return refuse("anchor-unavailable")
    if (active != null) return refuse("busy")

    val scanner = try {
      provider(caller)
    } catch (_: Exception) {
      return refuse("pairing-unavailable")
    }
    val mounted = Mounted(this, caller, lifecycle, anchor, tag, token, options, resolve)
    active = mounted
    mounted.launch(scanner)
  }

  /** From the JS thread: nothing can be saved after this returns, and the screen closes after it. */
  fun cancel(requestId: String) {
    if (!PairingScanPolicy.isRequest(requestId)) return
    requests.cancel(requestId)
    main.post { active?.takeIf { it.owner === this && it.request == requestId }?.session?.close() }
  }

  fun destroy() {
    destroyed = true
    if (Looper.myLooper() == Looper.getMainLooper()) closeOwned()
    else main.post(::closeOwned)
  }

  private fun closeOwned() {
    active?.takeIf { it.owner === this }?.session?.close()
  }

  private fun gateError(context: () -> Context?): String? = try {
    PairingActivityGate.error(context)
  } catch (_: Exception) {
    "pairing-unavailable"
  }

  internal class Mounted(
    val owner: AppSharePairingPresentation,
    caller: Activity,
    lifecycle: Lifecycle,
    anchor: AppSharePairingAnchorView,
    private val tag: Int,
    private val token: String,
    private val options: PairingScanOptions,
    resolve: (String) -> Unit,
  ) : DefaultLifecycleObserver {
    private val callerRef = WeakReference(caller)
    private val lifecycleRef = WeakReference(lifecycle)
    private val anchorRef = WeakReference(anchor)
    private var screen: AppSharePairingActivity? = null
    private var dismissed = false
    val request: String = options.requestId
    private val launchTimeout = Runnable { session.close("timeout") }
    val id: String = UUID.randomUUID().toString()
    val session = PairingScanSession(
      options = options,
      ownsPresentation = ::ownsAnchor,
      dispatch = { task -> owner.main.post(task) },
      dismiss = ::dismiss,
      resolve = { reply ->
        owner.requests.release(request)
        if (active === this) active = null
        resolve(reply)
      },
    )

    fun launch(provider: PairingScanProvider) {
      val caller = callerRef.get() ?: return session.close()
      lifecycleRef.get()?.addObserver(this)
      anchorRef.get()?.retireMount = { session.close() }
      session.open(provider)
      if (dismissed) return
      if (!owner.requests.admit(request, session.revoker())) return session.close()
      try {
        caller.startActivity(Intent(caller, AppSharePairingActivity::class.java).putExtra(SESSION, id))
        owner.main.postDelayed(launchTimeout, LAUNCH_TIMEOUT_MS)
      } catch (_: Exception) {
        session.close("not-presentable")
      }
    }

    fun bind(activity: AppSharePairingActivity): Boolean {
      if (dismissed || screen != null) return false
      if (!ownsAnchor()) {
        session.close()
        return false
      }
      owner.main.removeCallbacks(launchTimeout)
      screen = activity
      return true
    }

    fun retired(activity: AppSharePairingActivity) {
      if (screen === activity) session.close()
    }

    fun copy(key: String, fallback: String): String = options.copy[key] ?: fallback

    private fun ownsAnchor(): Boolean {
      val caller = callerRef.get() ?: return false
      return !dismissed && !owner.destroyed && screen?.isFinishing != true && !caller.isFinishing && !caller.isDestroyed &&
        anchorRef.get()?.belongsTo(caller, tag, token) == true
    }

    private fun dismiss() {
      dismissed = true
      owner.main.removeCallbacks(launchTimeout)
      lifecycleRef.get()?.removeObserver(this)
      anchorRef.get()?.retireMount = null
      screen?.finish()
      screen = null
    }

    override fun onStop(owner: LifecycleOwner) {
      if (callerRef.get()?.isFinishing == true) session.close()
    }

    override fun onDestroy(owner: LifecycleOwner) = session.close()
  }

  companion object {
    private const val LAUNCH_TIMEOUT_MS = 10_000L
    internal const val SESSION = "expo.modules.appsharenetwork.PAIRING_SESSION"
    private var active: Mounted? = null

    fun claim(id: String?, activity: AppSharePairingActivity): Mounted? =
      active?.takeIf { it.id == id && it.bind(activity) }
  }
}

private fun View.belongsTo(activity: Activity, nativeTag: Int, mountToken: String): Boolean {
  // React Native BaseViewManager.setTestId mirrors testID into the default View tag.
  if (!isAttachedToWindow || id != nativeTag || tag != mountToken) return false
  var current = context
  while (current is ContextWrapper) {
    if (current is Activity) return current === activity
    current = current.baseContext
  }
  return false
}
