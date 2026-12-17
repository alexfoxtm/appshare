package expo.modules.appsharemirror

import android.app.Activity
import android.os.Build
import android.view.Window
import android.view.WindowManager
import java.util.WeakHashMap

/**
 * Recents-preview protection for the one Activity, shared by every AppShare
 * view that can show the Mac (the Terminal and the Mirror): both can be
 * attached at once, so the first one to go must not expose the other.
 *
 * Android 13+ can hide only the Recents picture
 * ([Activity.setRecentsScreenshotEnabled]), which leaves the person's own
 * screenshots working. Older releases have only FLAG_SECURE; that fallback is
 * the same one the Terminal has always used.
 *
 * Main thread only: the views acquire and release from their attach paths.
 */
internal object RecentsProtection {
  internal class Entry {
    var count = 0
    var window: Window? = null
  }

  // Weak keys: an Activity is never kept by this table alone. Below API 33 an
  // entry's window is the Activity's own window, so it does hold the key until
  // release clears it; the last release removes the entry anyway.
  private val entries = WeakHashMap<Activity, Entry>()

  /** One view's share of the protection; release it exactly once. */
  class Hold internal constructor(private val activity: Activity, private val entry: Entry) {
    private var released = false

    fun release() {
      if (released) return
      released = true
      entry.count -= 1
      if (entry.count > 0) return
      if (Build.VERSION.SDK_INT >= 33) activity.setRecentsScreenshotEnabled(true)
      entry.window?.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
      entry.window = null
      entries.remove(activity)
    }
  }

  /** The first share hides the Recents picture; later shares only count. */
  fun acquire(activity: Activity?): Hold? {
    if (activity == null) return null
    val entry = entries.getOrPut(activity) { Entry() }
    entry.count += 1
    if (entry.count == 1) protect(activity, entry)
    return Hold(activity, entry)
  }

  private fun protect(activity: Activity, entry: Entry) {
    if (Build.VERSION.SDK_INT >= 33) {
      activity.setRecentsScreenshotEnabled(false)
      return
    }
    val window = activity.window
    // A flag set by someone else is never ours to clear on release.
    if ((window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0) return
    window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
    entry.window = window
  }
}
