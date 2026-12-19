package expo.modules.t3nativecontrols

import android.content.Context
import android.view.WindowInsets
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import expo.modules.kotlin.AppContext
import expo.modules.kotlin.functions.Queues
import expo.modules.kotlin.modules.Module
import expo.modules.kotlin.modules.ModuleDefinition
import expo.modules.kotlin.viewevent.EventDispatcher
import expo.modules.kotlin.views.ExpoView

class T3WindowInsetsModule : Module() {
  override fun definition() = ModuleDefinition {
    Name("T3WindowInsets")

    View(T3WindowInsetsView::class) {
      Events("onInsetsChange")
    }

    // The Mirror's immersive pass: both bars go while a live picture owns the
    // screen and come back on every leave. A swipe from an edge reveals them
    // transiently instead of pinning them, so the picture keeps its glass.
    AsyncFunction("setSystemBarsHidden") { hidden: Boolean ->
      val activity = appContext.currentActivity ?: return@AsyncFunction
      val window = activity.window
      val controller = WindowCompat.getInsetsController(window, window.decorView)
      if (hidden) {
        controller.systemBarsBehavior =
          WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        controller.hide(WindowInsetsCompat.Type.systemBars())
      } else {
        controller.show(WindowInsetsCompat.Type.systemBars())
      }
    }.runOnQueue(Queues.MAIN)
  }
}

/**
 * Reports the window's inset sources separately: the system bars, the display
 * cutout and the IME, each edge on its own. A merged safe area cannot tell a
 * left cutout from a right one, or the keyboard's bottom from the navigation
 * bar's, so the Mirror resolves them itself.
 */
class T3WindowInsetsView(
  context: Context,
  appContext: AppContext
) : ExpoView(context, appContext) {
  private val onInsetsChange by EventDispatcher()
  private var reported: Map<String, Any>? = null

  override fun onAttachedToWindow() {
    super.onAttachedToWindow()
    // A view added after the window's last dispatch starts from no insets.
    requestApplyInsets()
  }

  override fun onApplyWindowInsets(insets: WindowInsets): WindowInsets {
    val compat = WindowInsetsCompat.toWindowInsetsCompat(insets, this)
    fun edges(type: Int): T3WindowInsets.Edges {
      val frame = compat.getInsets(type)
      return T3WindowInsets.Edges(
        top = frame.top,
        right = frame.right,
        bottom = frame.bottom,
        left = frame.left
      )
    }
    val event = T3WindowInsets.event(
      systemBars = edges(WindowInsetsCompat.Type.systemBars()),
      displayCutout = edges(WindowInsetsCompat.Type.displayCutout()),
      ime = edges(WindowInsetsCompat.Type.ime()),
      imeVisible = compat.isVisible(WindowInsetsCompat.Type.ime()),
      density = resources.displayMetrics.density
    )
    if (event != reported) {
      reported = event
      onInsetsChange(event)
    }
    return super.onApplyWindowInsets(insets)
  }
}

/**
 * The inset-to-event mapping, kept free of Android types so the JVM test can
 * call it directly. Each source keeps its own four edges: nothing is copied
 * from one side to the other, and the IME never becomes a top or side inset.
 */
internal object T3WindowInsets {
  /** One source's edges in pixels, as the window reports them. */
  data class Edges(val top: Int, val right: Int, val bottom: Int, val left: Int) {
    /** The same edges in dp, the unit the JS layout uses. */
    fun inDp(density: Float): Map<String, Any> = mapOf(
      "top" to top / density,
      "right" to right / density,
      "bottom" to bottom / density,
      "left" to left / density
    )
  }

  fun event(
    systemBars: Edges,
    displayCutout: Edges,
    ime: Edges,
    imeVisible: Boolean,
    density: Float
  ): Map<String, Any> = mapOf(
    "systemBars" to systemBars.inDp(density),
    "displayCutout" to displayCutout.inDp(density),
    "ime" to ime.inDp(density),
    "imeVisible" to imeVisible
  )
}
