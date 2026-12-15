package expo.modules.t3nativecontrols

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.Build
import androidx.window.layout.FoldingFeature
import androidx.window.layout.WindowInfoTracker
import expo.modules.kotlin.AppContext
import expo.modules.kotlin.modules.Module
import expo.modules.kotlin.modules.ModuleDefinition
import expo.modules.kotlin.viewevent.EventDispatcher
import expo.modules.kotlin.views.ExpoView
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch

class T3FoldPostureModule : Module() {
  override fun definition() = ModuleDefinition {
    Name("T3FoldPosture")

    View(T3FoldPostureView::class) {
      Events("onHingeChange")
    }
  }
}

/**
 * Reports a fold crease, in this view's dp coordinates, while the device is bent: a vertical
 * hinge in book posture, or a horizontal hinge in tabletop or laptop posture. The hinge sensor is
 * only registered while a fold is on screen.
 */
class T3FoldPostureView(
  context: Context,
  appContext: AppContext
) : ExpoView(context, appContext), SensorEventListener {
  private val onHingeChange by EventDispatcher()
  private val sensorManager = context.getSystemService(SensorManager::class.java)
  private val hingeSensor =
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
      sensorManager?.getDefaultSensor(Sensor.TYPE_HINGE_ANGLE)
    } else {
      null
    }
  private var scope: CoroutineScope? = null
  private var fold: FoldingFeature? = null
  private var listening = false
  private var bent = false
  private var reported: Map<String, Any>? = null

  override fun onAttachedToWindow() {
    super.onAttachedToWindow()
    observeFold()
  }

  // The activity can be missing when the view first attaches, so layout passes retry.
  private fun observeFold() {
    if (scope != null || !isAttachedToWindow) return
    val activity = appContext.currentActivity ?: return
    scope = MainScope().also { scope ->
      scope.launch {
        WindowInfoTracker.getOrCreate(activity).windowLayoutInfo(activity).collect { info ->
          fold = info.displayFeatures.filterIsInstance<FoldingFeature>().firstOrNull()
          listen(fold != null)
          report()
        }
      }
    }
  }

  override fun onDetachedFromWindow() {
    scope?.cancel()
    scope = null
    listen(false)
    super.onDetachedFromWindow()
  }

  override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
    super.onLayout(changed, left, top, right, bottom)
    observeFold()
    if (changed) report()
  }

  override fun onSensorChanged(event: SensorEvent) {
    // Pixel foldables report the hinge in 5° steps and rest at 175° when nearly flat. Snapping at
    // 170° and releasing at 175° keeps a resting hinge from flapping the layout.
    val angle = event.values[0]
    bent = if (bent) angle < 175f else angle <= 170f
    report()
  }

  override fun onAccuracyChanged(sensor: Sensor, accuracy: Int) = Unit

  private fun listen(enabled: Boolean) {
    if (enabled == listening || hingeSensor == null) return
    listening = enabled
    if (enabled) {
      sensorManager.registerListener(this, hingeSensor, SensorManager.SENSOR_DELAY_UI)
    } else {
      sensorManager.unregisterListener(this)
      bent = false
    }
  }

  private fun report() {
    val feature = fold
    // Without a hinge sensor, the platform's half-opened posture is the closest signal.
    val hinge = if (
      feature != null &&
      T3FoldPosture.isAligned(
        hasSensor = hingeSensor != null,
        bent = bent,
        halfOpened = feature.state == FoldingFeature.State.HALF_OPENED
      )
    ) {
      val origin = IntArray(2).also { getLocationInWindow(it) }
      T3FoldPosture.hingeEvent(
        orientation = if (feature.orientation == FoldingFeature.Orientation.HORIZONTAL) {
          "horizontal"
        } else {
          "vertical"
        },
        left = feature.bounds.left,
        top = feature.bounds.top,
        right = feature.bounds.right,
        bottom = feature.bounds.bottom,
        originX = origin[0],
        originY = origin[1],
        density = resources.displayMetrics.density
      )
    } else {
      emptyMap()
    }
    if (hinge == reported) return
    reported = hinge
    onHingeChange(hinge)
  }
}

/**
 * The fold-to-event mapping, kept free of Android types so the JVM test can call it directly.
 * Coordinates are dp in the observing view's space; `windowX` and `windowY` are the crease's
 * position in window space, taken from the same bounds snapshot, which overlays anchored to the
 * window need.
 */
internal object T3FoldPosture {
  /** A hinge sensor reports the angle; without one, the platform's half-opened state decides. */
  fun isAligned(hasSensor: Boolean, bent: Boolean, halfOpened: Boolean): Boolean =
    if (hasSensor) bent else halfOpened

  fun hingeEvent(
    orientation: String,
    left: Int,
    top: Int,
    right: Int,
    bottom: Int,
    originX: Int,
    originY: Int,
    density: Float
  ): Map<String, Any> = mapOf(
    "orientation" to orientation,
    "x" to (left - originX) / density,
    "y" to (top - originY) / density,
    "windowX" to left / density,
    "windowY" to top / density,
    "width" to (right - left) / density,
    "height" to (bottom - top) / density
  )
}
