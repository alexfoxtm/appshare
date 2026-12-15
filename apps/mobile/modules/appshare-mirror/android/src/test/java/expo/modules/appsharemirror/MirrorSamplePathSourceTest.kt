package expo.modules.appsharemirror

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * The sample path's shape, checked on the source because the view is an
 * ExpoView and cannot run on a plain JVM: the pinch draws through the
 * TextureView matrix, never through layout, and a duplicate sample never
 * reaches `setTransform`.
 */
class MirrorSamplePathSourceTest {
  private val androidView = "android/src/main/java/expo/modules/appsharemirror/AppShareMirrorView.kt"
  private val surfaceOwner = "android/src/main/java/expo/modules/appsharemirror/MirrorSurfaceOwner.kt"

  private fun moduleRoot(): File {
    System.getProperty("mirror.module.root")?.let { return File(it).absoluteFile }
    System.getenv("MIRROR_MODULE_ROOT")?.let { return File(it).absoluteFile }
    var dir: File? = File(System.getProperty("user.dir")).absoluteFile
    while (dir != null) {
      if (File(dir, androidView).isFile) return dir
      if (File(dir, "apps/mobile/modules/appshare-mirror/$androidView").isFile) {
        return File(dir, "apps/mobile/modules/appshare-mirror")
      }
      if (File(dir, "src/main/java/expo/modules/appsharemirror/AppShareMirrorView.kt").isFile) {
        return dir.parentFile
      }
      dir = dir.parentFile
    }
    throw AssertionError(
      "appshare-mirror module not found from ${System.getProperty("user.dir")}; " +
        "pass -Dmirror.module.root=<.../modules/appshare-mirror>",
    )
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
  fun theSamplePathAppliesTheMatrixAndNeverRequestsLayout() {
    val view = source(androidView)
    for (signature in listOf(
      "private fun applyPinchSample(",
      "private fun applyTransform(",
      "private fun panBy(",
    )) {
      val body = body(view, signature)
      assertFalse("$signature must not request layout", body.contains("requestLayout"))
    }
    val sample = body(view, "private fun applyPinchSample(")
    assertTrue("the sample must apply the native matrix", sample.contains("applyTransform()"))
    // The JS event keeps its cadence; the sample never emits directly.
    assertTrue(sample.contains("emitViewportThrottled()"))
    assertFalse(sample.contains("emitViewportChange()"))
  }

  @Test
  fun aSampleReachesSetTransformOnlyThroughTheChangeGate() {
    val surface = source(surfaceOwner)
    val driver = source("android/src/main/java/expo/modules/appsharemirror/MirrorSurfaceTransform.kt")
    assertTrue(body(surface, "fun applyTransform(").contains("transformDriver.apply("))
    // The gate: duplicates return without drawing or invalidating.
    assertTrue(body(driver, "internal class MirrorTransformDriver(").contains(
      "MirrorSurfaceTransform.Change.UNCHANGED -> Unit",
    ))
    val drive = body(driver, "fun apply(")
    val draw = drive.indexOf("target.draw(transform)")
    val invalidate = drive.indexOf("target.invalidate()")
    assertTrue("the driver must draw", draw >= 0)
    assertTrue("the driver must invalidate after drawing", draw < invalidate)
    // One reused Matrix: setTransform copies it, so no per-sample Matrix.
    assertTrue(surface.contains("private val matrix = Matrix()"))
    assertTrue(body(surface, "override fun invalidate()").contains("texture.invalidate()"))
    assertTrue(body(surface, "override fun draw(").contains("texture.setTransform(matrix)"))
  }

  @Test
  fun thePanelRefreshRequestIsLocalAndTheStreamRateIsNot() {
    val surface = source(surfaceOwner)
    val request = body(surface, "fun requestHighRefresh(")
    assertTrue(request.contains("texture.setRequestedFrameRate("))
    assertTrue(request.contains("VANILLA_ICE_CREAM"))
    // The Mac's stream rate stays the kind-9 value the viewport sends.
    assertTrue(source(androidView).contains("session.paneDidChange(next, fps = 60, localCursor = true)"))
    // Nothing asks the decoder's Surface for a rate: that would change the stream.
    assertFalse(surface.contains(".setFrameRate("))
  }
}
