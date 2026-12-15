package expo.modules.appsharemirror

import android.app.Activity
import android.view.View
import android.view.ViewTreeObserver

/**
 * Observe actual decor focus without waiting for Expo to forward Activity
 * focus through RN. Registration and retirement run on the Android UI thread;
 * the bridge can ask for the currently registered decor from another thread.
 */
internal class HomeTerminalDecorFocus(private val owner: Any) {
  private inner class Binding(val activity: Activity, val decor: View) : View.OnAttachStateChangeListener {
    override fun onViewAttachedToWindow(view: View) {
      if (binding === this) attach(this)
    }

    override fun onViewDetachedFromWindow(view: View) {
      if (binding === this) detach()
    }
  }

  private inner class Registration(val binding: Binding, val tree: ViewTreeObserver) :
    ViewTreeObserver.OnWindowFocusChangeListener {
    override fun onWindowFocusChanged(hasFocus: Boolean) {
      if (registration === this) HomeTerminalAdmission.setWindowFocused(owner, this, hasFocus)
    }
  }

  private var binding: Binding? = null
  @Volatile private var registration: Registration? = null

  fun observe(activity: Activity?) {
    val decor = activity?.window?.peekDecorView()
    val previous = binding
    if (previous != null && previous.activity === activity && previous.decor === decor) {
      if (registration == null && previous.decor.isAttachedToWindow) attach(previous)
      return
    }
    close()
    if (activity == null || decor == null) return
    val next = Binding(activity, decor)
    binding = next
    decor.addOnAttachStateChangeListener(next)
    if (decor.isAttachedToWindow) attach(next)
  }

  fun windowFor(activity: Activity?): View? =
    registration?.binding?.takeIf { it.activity === activity }?.decor

  fun close() {
    detach()
    binding?.let { it.decor.removeOnAttachStateChangeListener(it) }
    binding = null
  }

  private fun attach(binding: Binding) {
    val tree = binding.decor.viewTreeObserver
    if (registration != null || !tree.isAlive) return
    val next = Registration(binding, tree)
    tree.addOnWindowFocusChangeListener(next)
    HomeTerminalAdmission.observeWindow(owner, binding.decor, next, binding.decor.hasWindowFocus())
    registration = next
  }

  private fun detach() {
    val previous = registration ?: return
    registration = null
    HomeTerminalAdmission.forgetWindow(owner, previous)
    if (previous.tree.isAlive) previous.tree.removeOnWindowFocusChangeListener(previous)
  }
}
