package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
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
    val request = body(surface, "fun requestHighRefresh(")
    assertTrue(request.contains("texture.setRequestedFrameRate("))
    assertTrue(request.contains("VANILLA_ICE_CREAM"))
    // The Mac's stream rate stays the kind-9 value the viewport sends: the
    // wanted cap, never the panel hint the gesture asks for.
    assertTrue(source(androidView).contains("session.paneDidChange(next, fps = frameRate, localCursor = true)"))
    // Nothing asks the decoder's Surface for a rate: that would change the stream.
    assertFalse(surface.contains(".setFrameRate("))
  }

  @Test
  fun theLiftAskIsOneKind44AndOnlyAfterAPinchAboveFit() {
    val view = source(androidView)
    val end = body(view, "private fun endStroke(")
    val guard = end.indexOf("if (mode != StrokeMode.PINCH)")
    val settle = end.indexOf("scheduleLiftAsk(settled)")
    assertTrue("endStroke must guard the lift ask on the pinch mode", guard >= 0)
    assertTrue("endStroke must offer the settled zoom to the lift ask", settle > guard)
    // A tap or scroll returns before the ask: without that return the settle
    // below runs for every stroke mode, not only a pinch.
    assertTrue(
      "the non-pinch branch must return before the lift ask",
      blockAt(end, guard).trimEnd().endsWith("return"),
    )

    // Exactly one kind-44 write, and only after the throttled decision.
    val run = body(view, "private fun runLiftAsk(")
    assertEquals(1, Regex("\\bsession\\.requestPictureKeyframe\\(").findAll(run).count())
    assertTrue("the ask must go through the throttle", run.contains("liftAsk.take("))
    assertTrue("an active stroke must stop the ask", run.contains("strokeMode != StrokeMode.NONE"))
    assertTrue("a fit picture must stop the ask", run.contains("zoom <= MirrorGeometry.MIN_ZOOM"))
    assertTrue("a hidden picture must stop the ask", run.contains("presentationCurrent()"))
    for (forbidden in listOf(
      "paneDidChange", "changeQuality", "sendViewportChange", "sendInput", "MirrorWireKind",
    )) {
      assertFalse("the lift ask must not send $forbidden", run.contains(forbidden))
    }

    // Every way the settle can go stale drops it before it runs.
    for (owner in listOf(
      "private fun cancelStroke(",
      "private fun markPictureHidden(",
      "private fun clearPicture(",
      "private fun setFirstPicture(",
      "private fun applyInputMode(",
      "fun detach(",
    )) {
      assertTrue("$owner must cancel the pending lift ask", body(view, owner).contains("cancelLiftAsk()"))
    }
    // Each early-returning contact path cancels in place: the direct-touch
    // down, the system cancel, and the Touchpad down and cancel.
    assertFollows(view, "MotionEvent.ACTION_DOWN -> {", "cancelLiftAsk()")
    assertFollows(
      view, "liftTransition(remaining = 0, liftedX = null, liftedY = null)", "cancelLiftAsk()",
    )
    val trackpad = view.indexOf("private fun handleTrackpad(")
    assertTrue("missing handleTrackpad", trackpad >= 0)
    assertFollows(view, "MotionEvent.ACTION_DOWN ->", "cancelLiftAsk()", from = trackpad)
    assertFollows(view, "MotionEvent.ACTION_CANCEL ->", "cancelLiftAsk()", from = trackpad)
  }

  /** The braced block starting at the first `{` at or after [from]. */
  private fun blockAt(source: String, from: Int): String {
    val open = source.indexOf('{', from)
    assertTrue("missing block at $from", open >= 0)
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
    throw AssertionError("unbalanced block at $from")
  }

  /** Asserts [needle] appears in [source] within [window] characters after [anchor]. */
  private fun assertFollows(
    source: String,
    anchor: String,
    needle: String,
    from: Int = 0,
    window: Int = 300,
  ) {
    val start = source.indexOf(anchor, from)
    assertTrue("missing anchor: $anchor", start >= 0)
    val slice = source.substring(start, minOf(source.length, start + window))
    assertTrue("'$needle' must follow '$anchor'", slice.contains(needle))
  }
}
