package expo.modules.appsharemirror

import android.app.Activity
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
class HomeTerminalDecorFocusTest {
  @Test
  fun physicalFocusRoundTripSpendsUntakenOwnerWithoutAnyForwardedActivityFocus() {
    val controller = Robolectric.buildActivity(Activity::class.java).setup().windowFocusChanged(true)
    val module = Any()
    val focus = HomeTerminalDecorFocus(module)
    val mac = "0123456789ABCDEF"
    val revision = "rev_1"
    try {
      HomeTerminalAdmission.bindModule(module, resumed = true)
      val activity = controller.get()
      focus.observe(activity)
      val decor = checkNotNull(focus.windowFor(activity))
      assertTrue(decor.hasWindowFocus())
      assertTrue(HomeTerminalAdmission.reserve("untaken", mac, revision, true, module, decor))

      // Android ViewRoot delivers both events. There is intentionally no RN
      // module in this fixture to forward focus, refresh, or cancel anything.
      controller.windowFocusChanged(false)
      assertFalse(decor.hasWindowFocus())
      controller.windowFocusChanged(true)
      assertTrue(decor.hasWindowFocus())
      assertNull(HomeTerminalAdmission.claim("untaken", mac, revision, module, decor))
      assertFalse(HomeTerminalAdmission.reserve("untaken", mac, revision, true, module, decor))

      assertTrue(HomeTerminalAdmission.reserve("opened", mac, revision, true, module, decor))
      val opened = checkNotNull(HomeTerminalAdmission.claim("opened", mac, revision, module, decor))
      controller.windowFocusChanged(false)
      controller.windowFocusChanged(true)
      assertTrue(HomeTerminalAdmission.isHeld(opened))
      assertNotNull(focus.windowFor(activity))
      focus.close()
      assertNull(focus.windowFor(activity))
      assertTrue(HomeTerminalAdmission.isHeld(opened))
    } finally {
      focus.close()
      HomeTerminalAdmission.invalidate()
      controller.pause().stop().destroy()
    }
  }
}
