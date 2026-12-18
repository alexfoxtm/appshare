package expo.modules.appsharehome

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import android.os.Handler
import android.os.Looper
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import expo.modules.appsharenetwork.AppSharePairingAnchorView
import expo.modules.kotlin.AppContext
import expo.modules.kotlin.Promise
import java.util.UUID
import java.util.concurrent.atomic.AtomicReference

class HomePairingAnchor(context: Context, appContext: AppContext) :
  AppSharePairingAnchorView(context, appContext) {
  internal var retire: (() -> Unit)? = null

  override fun setTag(tag: Any?) {
    val old = this.tag
    super.setTag(tag)
    if (old != tag) retire?.invoke()
  }

  override fun onDetachedFromWindow() {
    retire?.invoke()
    super.onDetachedFromWindow()
  }

  internal fun matches(activity: Activity, nativeTag: Int, mount: String): Boolean {
    if (!isAttachedToWindow || id != nativeTag || tag != mount) return false
    var wrapper = context
    while (wrapper is ContextWrapper) {
      if (wrapper is Activity) return wrapper === activity
      wrapper = wrapper.baseContext
    }
    return false
  }
}

internal fun failed(code: String) = mapOf("status" to "failed", "code" to code)
internal val cancelled = mapOf("status" to "cancelled")

internal fun homeOutcome(result: Map<String, String>, affirmative: Boolean, lost: Boolean) = when {
  affirmative && (lost || result["status"] != "saved") -> failed("unconfirmed")
  lost -> cancelled
  else -> result
}

internal class HomePresentation private constructor(
  private val owner: AppShareHomeModule, private val caller: Activity,
  private val anchor: HomePairingAnchor, private val tag: Int, private val mount: String,
  private val requestId: String, val copy: Map<String, String>, val code: String?,
  private val promise: Promise,
) : DefaultLifecycleObserver {
  private val handle = UUID.randomUUID().toString()
  private val lifecycle = (caller as LifecycleOwner).lifecycle
  private val timeout = Runnable { finish(failed("unavailable")) }
  private var screen: HomePairingActivity? = null
  private var outcome: Map<String, String>? = null
  private var affirmative = false
  @Volatile var open = true
    private set

  @Volatile private var revoked = false
  fun owned() = open && !revoked && module.get() === owner && !owner.requests.isCancelled(requestId)

  fun current() = owned() && active === this && !caller.isDestroyed && !caller.isFinishing &&
    anchor.matches(caller, tag, mount)

  private fun launch() {
    active = this
    anchor.retire = { finish(cancelled) }
    lifecycle.addObserver(this)
    main.postDelayed(timeout, 10_000)
    try {
      caller.startActivity(Intent(caller, HomePairingActivity::class.java).putExtra(HANDLE, handle))
    } catch (_: Exception) {
      finish(failed("unavailable"))
    }
  }

  override fun onDestroy(owner: LifecycleOwner) = finish(cancelled)
  override fun onStop(owner: LifecycleOwner) {
    if (caller.isFinishing || (screen == null && caller.isChangingConfigurations)) finish(cancelled)
  }

  fun finish(result: Map<String, String>) {
    if (!open) return
    open = false
    main.removeCallbacks(timeout)
    lifecycle.removeObserver(this)
    anchor.retire = null
    affirmative = screen?.uncertain == true
    outcome = result
    val activity = screen
    if (activity == null) settle() else {
      activity.teardown()
      activity.finish()
    }
  }

  fun destroyed(activity: HomePairingActivity) {
    if (screen !== activity) return
    if (open) finish(cancelled)
    screen = null
    settle()
  }

  private fun settle() {
    val result = outcome ?: return
    outcome = null
    if (active === this) active = null
    promise.resolve(homeOutcome(result, affirmative, revoked || !owns(owner) || owner.requests.isCancelled(requestId)))
  }

  companion object {
    const val HANDLE = "expo.modules.appsharehome.handle"
    private val main = Handler(Looper.getMainLooper())
    private val module = AtomicReference<AppShareHomeModule?>()
    private var active: HomePresentation? = null
    private val keys = setOf("choose","unverified","scan","cancel","permission","compare","accept",
      "decline","waiting","discovering","unconfirmed")

    fun register(owner: AppShareHomeModule) {
      module.set(owner)
      main.post { active?.takeUnless { it.owner === module.get() }?.finish(cancelled) }
    }

    fun owns(owner: AppShareHomeModule) = module.get() === owner

    fun cancel(owner: AppShareHomeModule, id: String? = null) {
      val action = Runnable {
        active?.takeIf { it.owner === owner && (id == null || it.requestId == id) }?.finish(cancelled)
      }
      if (Looper.myLooper() == Looper.getMainLooper()) action.run() else main.post(action)
    }

    fun captureForget(owner: AppShareHomeModule): () -> Boolean {
      val previous = active?.takeIf { it.owner === owner }
      return {
        if (!owns(owner)) false else {
          if (previous != null) {
            previous.revoked = true
            main.post { previous.finish(cancelled) }
          }
          true
        }
      }
    }

    fun destroy(owner: AppShareHomeModule) {
      module.compareAndSet(owner, null)
      cancel(owner)
    }

    fun present(owner: AppShareHomeModule, app: AppContext, raw: Any?, promise: Promise) {
      if (active != null) return promise.resolve(failed("busy"))
      val request = try {
        val data = raw as Map<*, *>
        require(data.keys.all { it in setOf("anchorTag","mountToken","requestId","copy","code") } &&
          "anchorTag" in data && "mountToken" in data && "requestId" in data && "copy" in data)
        val code = (data["code"] as String?)?.also { require(it.matches(Regex("\\d{6}"))) }
        val number = data["anchorTag"] as Number
        val tag = number.toInt()
        require(tag > 0 && tag.toDouble() == number.toDouble())
        val mount = data["mountToken"] as String
        val id = data["requestId"] as String
        require(token.matches(mount) && token.matches(id))
        val fields = data["copy"] as Map<*, *>
        require(fields.keys == keys)
        val copy = keys.associateWith { key ->
          (fields[key] as String).also {
            require(it.length <= 256 && it.isNotBlank() && !unsafeText.containsMatchIn(it))
          }
        }
        val caller = checkNotNull(app.currentActivity)
        val anchor = checkNotNull(app.findView<HomePairingAnchor>(tag))
        check((caller as LifecycleOwner).lifecycle.currentState == Lifecycle.State.RESUMED &&
          anchor.hasWindowFocus() && !caller.isFinishing && !caller.isDestroyed &&
          anchor.matches(caller, tag, mount) && owns(owner))
        HomePresentation(owner, caller, anchor, tag, mount, id, copy, code, promise)
      } catch (_: Exception) {
        return promise.resolve(failed("unavailable"))
      }
      if (!owns(owner) || !owner.requests.launch(request.requestId, request::launch)) promise.resolve(cancelled)
    }

    fun claim(handle: String?, screen: HomePairingActivity): HomePresentation? {
      val request = active?.takeIf { it.handle == handle && it.screen == null && it.current() } ?: return null
      request.screen = screen
      main.removeCallbacks(request.timeout)
      return request
    }
  }
}
