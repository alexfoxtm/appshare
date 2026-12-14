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
    val apply = body(surface, "fun applyTransform(")
    val gate = apply.indexOf("MirrorSurfaceTransform.Change.UNCHANGED -> return")
    val set = apply.indexOf("texture.setTransform(")
    assertTrue("applyTransform must branch on the change gate", gate >= 0)
    assertTrue("the gate must come before setTransform", gate < set)
    // One reused Matrix: setTransform copies it, so no per-sample Matrix.
    assertTrue(surface.contains("private val matrix = Matrix()"))
    assertFalse(apply.contains("Matrix()"))
  }

  /**
   * The runtime allocation bound needs ThreadMXBean and runs in the JVM
   * harness (tests/run-android.sh, tests/MirrorPinchAllocationTest.kt). Here
   * the shape is what can be checked: every per-sample write goes into state
   * created once, never into a fresh object.
   */
  @Test
  fun thePerSamplePathWritesIntoReusedState() {
    val pinch = source("android/src/main/java/expo/modules/appsharemirror/MirrorPinch.kt")
    assertTrue(pinch.contains("private val step = MirrorGeometry.ZoomState()"))
    val sample = body(pinch, "fun sample(spacing: Double, midX: Double, midY: Double)")
    assertTrue("the sample must write into the reused step", sample.contains("out = step"))
    for (allocation in listOf(
      "ZoomState(", "Point(", "Size(", "pinchStep(", "listOf(", "mutableListOf(",
    )) {
      assertFalse("a sample must not allocate via $allocation", sample.contains(allocation))
    }

    val transform = source("android/src/main/java/expo/modules/appsharemirror/MirrorSurfaceTransform.kt")
    val compute = body(transform, "fun compute(")
    for (allocation in listOf("Matrix(", "ZoomState(", "Point(", "Size(")) {
      assertFalse("a transform must not allocate via $allocation", compute.contains(allocation))
    }
    assertTrue(compute.contains("scaleX = nextScaleX"))
    assertTrue(compute.contains("translateY = nextTranslateY"))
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
