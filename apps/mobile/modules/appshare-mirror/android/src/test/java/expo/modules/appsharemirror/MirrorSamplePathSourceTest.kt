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

  @Test
  fun thePanelRefreshRequestIsLocalAndTheStreamRateIsNot() {
    val surface = source(surfaceOwner)
    val view = source(androidView)
    val request = body(surface, "fun requestHighRefresh(")
    assertTrue(request.contains("texture.setRequestedFrameRate("))
    assertTrue(request.contains("VANILLA_ICE_CREAM"))
    // The panel hint is a local compositor vote: it never sends a viewport.
    assertFalse(request.contains("paneDidChange"))

    // The frame-rate-preference lane moved the view from `fps = 60` to
    // `fps = frameRate`: the Mac's stream rate is the preference, so every
    // send must pass it and no literal or refresh category may appear.
    assertTrue(view.contains("session.paneDidChange(next, fps = frameRate, localCursor = true)"))
    val sentRates = Regex("""fps\s*=\s*([A-Za-z0-9_.]+)""")
      .findAll(view)
      .map { it.groupValues[1] }
      .toList()
    assertTrue("the view must send a frame rate", sentRates.isNotEmpty())
    assertTrue("only frameRate may be sent, got $sentRates", sentRates.all { it == "frameRate" })
    // The stream rate never reads the panel refresh: that would tie them.
    assertFalse(view.contains("REQUESTED_FRAME_RATE"))
    assertFalse(view.contains("setRequestedFrameRate"))
    // Nothing asks the decoder's Surface for a rate: that would change the stream.
    assertFalse(surface.contains(".setFrameRate("))
  }
}
