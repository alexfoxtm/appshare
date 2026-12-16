package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Omitted, Auto and a manual cap are three states, and React Native recycles
 * the Android view between components: `onDropViewInstance` returns the view
 * to a pool, and the next component applies only the props it has. The holder
 * is what the view and the module wiring use, so this proves both the numbers
 * on the wire and that a recycled view keeps nothing from its last use.
 */
class MirrorStreamPreferencesTest {
  private val pane = MirrorGeometry.Size(390.0, 844.0)

  private fun MirrorStreamPreferences.viewport(
    displayRefresh: Int = 60,
    powerSave: Boolean = false,
  ): MirrorViewportMessage = checkNotNull(
    mirrorViewportMessage(
      pane, localCursor = true,
      fps = rate(displayRefresh, powerSave),
      maxStreamLongEdge = maxStreamLongEdge,
      autoFPS = autoFPS,
    ),
  )

  @Test
  fun anOmittedPreferenceIsNotAuto() {
    val preferences = MirrorStreamPreferences()
    assertNull("a fresh view has no choice", preferences.maxFrameRate)
    assertTrue(preferences.followsDisplay)
    assertFalse("an unread preference must not claim Auto", preferences.autoFPS)
    val omitted = preferences.viewport(displayRefresh = 60)
    assertEquals(60, omitted.fps)
    assertFalse(omitted.autoFPS)
    assertNull(omitted.maxStreamLongEdge)
  }

  @Test
  fun autoFollowsTheDisplayAndClaimsIt() {
    val preferences = MirrorStreamPreferences()
    preferences.frameRate(0)
    assertTrue(preferences.followsDisplay)
    assertTrue(preferences.autoFPS)
    assertEquals(60, preferences.viewport(displayRefresh = 60).fps)
    assertTrue(preferences.viewport(displayRefresh = 60).autoFPS)
    assertEquals(120, preferences.viewport(displayRefresh = 120).fps)
    // Power save caps the followed display at 60.
    assertEquals(60, preferences.viewport(displayRefresh = 120, powerSave = true).fps)
  }

  @Test
  fun aManualCapIsItsOwnRateAndNeverClaimsAuto() {
    val preferences = MirrorStreamPreferences()
    preferences.frameRate(30)
    assertFalse(preferences.followsDisplay)
    assertFalse(preferences.autoFPS)
    val manual = preferences.viewport(displayRefresh = 120)
    assertEquals(30, manual.fps)
    assertFalse(manual.autoFPS)
    // Power save does not rewrite a chosen cap; the wire clamp still applies.
    assertEquals(30, preferences.viewport(displayRefresh = 120, powerSave = true).fps)
    preferences.frameRate(500)
    assertEquals(120, preferences.viewport().fps)
  }

  @Test
  fun aRecycledViewKeepsNothingFromThePreviousComponent() {
    val preferences = MirrorStreamPreferences()
    // The previous component chose a manual cap and a resolution.
    preferences.frameRate(30)
    preferences.longEdge(3840)
    // onDropViewInstance: React Native can reuse this exact view.
    preferences.reset()
    assertNull(preferences.maxFrameRate)
    assertEquals(0, preferences.maxStreamLongEdge)
    // The next component omits both props.
    val next = preferences.viewport(displayRefresh = 60)
    assertEquals("a recycled view follows the display, not the old cap", 60, next.fps)
    assertFalse("a recycled view must not replay the old Auto", next.autoFPS)
    assertNull("a recycled view must not keep the old resolution", next.maxStreamLongEdge)

    // The next component's explicit Auto and manual cap still win over the reset.
    preferences.frameRate(0)
    assertTrue(preferences.viewport().autoFPS)
    preferences.reset()
    preferences.frameRate(45)
    assertEquals(45, preferences.viewport(displayRefresh = 60).fps)
  }

  private fun moduleRoot(): File {
    val androidView =
      "android/src/main/java/expo/modules/appsharemirror/AppShareMirrorView.kt"
    System.getProperty("mirror.module.root")?.let { return File(it).absoluteFile }
    System.getenv("MIRROR_MODULE_ROOT")?.let { return File(it).absoluteFile }
    var dir: File? = File(System.getProperty("user.dir")).absoluteFile
    while (dir != null) {
      if (File(dir, androidView).isFile) return dir
      if (File(dir, "apps/mobile/modules/appshare-mirror/$androidView").isFile) {
        return File(dir, "apps/mobile/modules/appshare-mirror")
      }
      dir = dir.parentFile
    }
    throw AssertionError("appshare-mirror module not found from ${System.getProperty("user.dir")}")
  }

  private fun source(relative: String): String = File(moduleRoot(), relative).readText()

  @Test
  fun theModuleKeepsOmittedUnknownAndResetsARecycledView() {
    val module =
      source("android/src/main/java/expo/modules/appsharemirror/AppShareMirrorModule.kt")
    val view = source("android/src/main/java/expo/modules/appsharemirror/AppShareMirrorView.kt")
    val prop = module
      .substringAfter("Prop(\"maxFrameRate\")")
      .substringBefore("Prop(\"maxStreamLongEdge\")")
    assertTrue(prop.contains("view.maxFrameRate = maxFrameRate"))
    assertFalse("an omitted prop must stay unknown, not become Auto", prop.contains("?: 0"))

    val recycling = module
      .substringAfter("OnViewDestroys { view: AppShareMirrorView ->")
      .substringBefore("}")
    assertTrue("the module resets the view React Native recycles", recycling.contains("resetForRecycle()"))
    val reset = view.substringAfter("internal fun resetForRecycle()").substringBefore("}")
    assertTrue(reset.contains("preferences.reset()"))
    assertTrue(
      "the view sends Auto only from the preferences",
      view.contains("val auto = preferences.autoFPS"),
    )
  }
}
