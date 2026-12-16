package expo.modules.appsharenetwork

import android.annotation.SuppressLint
import android.view.MotionEvent
import android.widget.Button
import androidx.activity.ComponentActivity
import androidx.lifecycle.Lifecycle
import kotlin.math.roundToInt

/**
 * When a tap on the pairing screen counts. Another window over any part of it could hide the
 * digits while leaving the button clear, so partly covered is refused like fully covered.
 */
internal object PairingTap {
  private const val COVERED =
    MotionEvent.FLAG_WINDOW_IS_OBSCURED or MotionEvent.FLAG_WINDOW_IS_PARTIALLY_OBSCURED

  fun uncovered(eventFlags: Int): Boolean = eventFlags and COVERED == 0

  fun live(resumed: Boolean, focused: Boolean): Boolean = resumed && focused
}

/** Every button on the pairing screen. Back stays available when a tap is refused. */
@SuppressLint("ViewConstructor", "AppCompatCustomView")
internal class PairingButton(activity: ComponentActivity, label: String, action: () -> Unit) : Button(activity) {
  init {
    text = label
    isAllCaps = false
    minHeight = (resources.displayMetrics.density * 48).roundToInt()
    setOnClickListener {
      val resumed = activity.lifecycle.currentState == Lifecycle.State.RESUMED
      if (PairingTap.live(resumed, activity.hasWindowFocus())) action()
    }
  }

  override fun onFilterTouchEventForSecurity(event: MotionEvent): Boolean =
    PairingTap.uncovered(event.flags) && super.onFilterTouchEventForSecurity(event)
}
