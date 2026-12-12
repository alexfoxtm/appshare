package expo.modules.t3nativecontrols

import android.content.Context
import android.view.View
import expo.modules.kotlin.AppContext
import expo.modules.kotlin.views.ExpoView

// A decor-local binding keeps dialogs and other activities out of the policy.
class T3MirrorOrientation(private val changed: () -> Unit) {
  private var generation = 0L
  private var owner: T3MirrorOrientationView? = null
  val focused: Boolean get() = owner?.mirror == true

  fun bind(decor: View) {
    decor.setTag(R.id.t3_mirror_orientation, this)
  }

  fun destroy(decor: View) {
    decor.setTag(R.id.t3_mirror_orientation, null)
    owner = null
    generation = Long.MAX_VALUE
  }

  internal fun attach(view: T3MirrorOrientationView) {
    if (view.generation < generation) return
    generation = view.generation
    owner = view
    changed()
  }

  internal fun detach(view: T3MirrorOrientationView) {
    if (owner !== view) return
    owner = null
    changed()
  }
}

class T3MirrorOrientationView(context: Context, appContext: AppContext) : ExpoView(context, appContext) {
  private companion object {
    var nextGeneration = 0L
  }

  internal val generation = ++nextGeneration
  private var revision = -1L
  private var host: T3MirrorOrientation? = null
  internal var mirror = false
    private set

  fun update(snapshot: String) {
    val next = snapshot.substringBefore(':').toLongOrNull() ?: return
    if (next <= revision) return
    revision = next
    mirror = snapshot.substringAfter(':', "").isNotEmpty()
    host?.attach(this)
  }

  override fun onAttachedToWindow() {
    super.onAttachedToWindow()
    host = rootView.getTag(R.id.t3_mirror_orientation) as? T3MirrorOrientation
    host?.attach(this)
  }

  override fun onDetachedFromWindow() {
    val previous = host
    host = null
    previous?.detach(this)
    super.onDetachedFromWindow()
  }
}
