package expo.modules.appsharemirror

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The Android mirror controls' TalkBack contract: every control the module
 * owns has a content description, the picture exposes it, and a surface that
 * only renders or blocks is never an unnamed accessibility stop.
 */
class MirrorControlDescriptionsTest {
  private val androidView =
    "android/src/main/java/expo/modules/appsharemirror/AppShareMirrorView.kt"

  private fun moduleRoot(): File {
    System.getProperty("mirror.module.root")?.let { return File(it).absoluteFile }
    System.getenv("MIRROR_MODULE_ROOT")?.let { return File(it).absoluteFile }
    var dir: File? = File(System.getProperty("user.dir")).absoluteFile
    while (dir != null) {
      if (File(dir, androidView).isFile) return dir
      if (File(dir, "apps/mobile/modules/appshare-mirror/$androidView").isFile) {
        return File(dir, "apps/mobile/modules/appshare-mirror")
      }
      // Gradle runs the module's unit tests with its android/ directory as cwd.
      if (File(dir, "src/main/java/expo/modules/appsharemirror/AppShareMirrorView.kt").isFile) {
        return dir.parentFile
      }
      dir = dir.parentFile
    }
    throw AssertionError("appshare-mirror module not found from ${System.getProperty("user.dir")}")
  }

  private fun source(relative: String): String = File(moduleRoot(), relative).readText()

  private fun view(name: String): String =
    source("android/src/main/java/expo/modules/appsharemirror/$name.kt")

  @Test
  fun everyControlHasOneNonEmptyDescription() {
    assertTrue("the module owns at least one mirror control", MirrorControl.entries.isNotEmpty())
    for (control in MirrorControl.entries) {
      assertTrue(
        "${control.name} must have a content description",
        control.contentDescription.isNotBlank(),
      )
    }
    assertEquals(
      "two controls must not share one description",
      MirrorControl.entries.size,
      MirrorControl.entries.map { it.contentDescription }.toSet().size,
    )
  }

  @Test
  fun everyControlIsWiredToAView() {
    val sources = File(moduleRoot(), "android/src/main/java/expo/modules/appsharemirror")
      .listFiles()
      .orEmpty()
      .filter { it.isFile && it.extension == "kt" }
      .joinToString("\n") { it.readText() }
    for (control in MirrorControl.entries) {
      assertTrue(
        "${control.name} is declared but no view exposes it",
        sources.contains("MirrorControl.${control.name}"),
      )
    }
  }

  @Test
  fun thePictureExposesItsDescription() {
    val picture = view("AppShareMirrorView")
    assertTrue(
      "the Mirror picture must set its content description",
      picture.contains("contentDescription = MirrorControl.PICTURE.contentDescription"),
    )
  }

  @Test
  fun aSurfaceThatOnlyRendersOrBlocksIsNotAControl() {
    assertTrue(
      "the streaming texture must stay out of the accessibility tree",
      view("MirrorSurfaceOwner")
        .contains("texture.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO"),
    )
    assertTrue(
      "the suspended-Terminal cover must stay out of the accessibility tree",
      view("HomeTerminalView")
        .contains("cover.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO"),
    )
  }
}
