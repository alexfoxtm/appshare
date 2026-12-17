package expo.modules.appsharemirror

import android.app.Activity
import java.io.File
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * The Recents-preview share must survive an attach that runs before the
 * Activity exists: a null activity takes no hold, and the next window focus
 * takes it. [AppShareMirrorView] is an ExpoView and cannot be instantiated on
 * a plain JVM, so the retry is audited as a source contract (the way
 * [MirrorFocusWiringTest] audits the focus path) next to the real
 * [RecentsProtection] behavior it drives.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
class MirrorRecentsWiringTest {
  private val androidView =
    "android/src/main/java/expo/modules/appsharemirror/AppShareMirrorView.kt"

  private fun moduleRoot(): File {
    val configured = System.getProperty("mirror.module.root") ?: System.getenv("MIRROR_MODULE_ROOT")
    if (configured != null) return File(configured).absoluteFile
    var dir: File? = File(System.getProperty("user.dir")).absoluteFile
    while (dir != null) {
      val at: File = dir
      if (File(at, androidView).isFile) return at
      if (File(at, "apps/mobile/modules/appshare-mirror/$androidView").isFile) {
        return File(at, "apps/mobile/modules/appshare-mirror")
      }
      if (File(at, "src/main/java/expo/modules/appsharemirror/AppShareMirrorView.kt").isFile) {
        return at.parentFile
      }
      dir = at.parentFile
    }
    throw AssertionError("appshare-mirror module not found from ${System.getProperty("user.dir")}")
  }

  private fun source(relative: String): String = File(moduleRoot(), relative).readText()

  /** The body of the first declaration containing [signature], brace-matched. */
  private fun body(source: String, signature: String): String {
    val start = source.indexOf(signature)
    assertTrue("missing declaration: $signature", start >= 0)
    val open = source.indexOf('{', start)
    assertTrue("missing body: $signature", open >= 0)
    var depth = 0
    for (index in open until source.length) {
      when (source[index]) {
        '{' -> depth += 1
        '}' -> {
          depth -= 1
          if (depth == 0) return source.substring(open + 1, index)
        }
      }
    }
    throw AssertionError("unbalanced body: $signature")
  }

  @Test
  fun aNullActivityAtAttachLeavesNoHoldAndAWindowFocusAcquiresOne() {
    // The behavior of the two calls the view makes, against the real share.
    assertNull("a null activity takes no hold", RecentsProtection.acquire(null))
    val controller = Robolectric.buildActivity(Activity::class.java).setup()
    try {
      val activity = controller.get()
      val hold = checkNotNull(RecentsProtection.acquire(activity)) {
        "a later call with an activity takes the hold"
      }
      hold.release()

      // The wiring that makes the later call happen: attach tries once, and
      // a gained window focus retries because the activity may not exist yet.
      val view = source(androidView)
      assertTrue(
        "the attach path takes the first hold",
        body(view, "override fun onAttachedToWindow(").contains("protectRecents()"),
      )
      val protect = body(view, "private fun protectRecents(")
      assertTrue("an existing hold is never taken twice", protect.contains("if (recentsHold != null) return"))
      assertTrue(
        "the hold names the current activity",
        protect.contains("RecentsProtection.acquire(appContext.currentActivity)"),
      )
      assertTrue(
        "a gained window focus retries the hold",
        body(view, "override fun onWindowFocusChanged(").contains("if (hasWindowFocus) protectRecents()"),
      )
    } finally {
      controller.pause().stop().destroy()
    }
  }
}
