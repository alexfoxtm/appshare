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
  fun theSamplePathUpdatesTheModelAndNeverRequestsLayout() {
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
    // The sample only updates the model; the coalesced frame applies it.
    assertFalse("the sample must not apply the matrix itself", sample.contains("applyTransform()"))
    assertTrue("the sample must schedule the native matrix", sample.contains("scheduleTransform()"))
    // The JS event keeps its cadence; the sample never emits directly.
    assertTrue(sample.contains("emitViewportThrottled()"))
    assertFalse(sample.contains("emitViewportChange()"))
  }

  @Test
  fun oneChoreographerFrameAppliesTheNewestSampleAndReleaseCancelsIt() {
    val view = source(androidView)
    val schedule = body(view, "private fun scheduleTransform(")
    assertTrue(schedule.contains("transformFrames.offer("))
    assertTrue(schedule.contains("postFrameCallback("))
    val cancel = body(view, "private fun cancelScheduledTransform(")
    assertTrue(cancel.contains("transformFrames.cancel()"))
    assertTrue(cancel.contains("removeFrameCallback("))
    val frame = body(view, "private val applyTransformFrame = Choreographer.FrameCallback ")
    assertTrue("the frame applies the coalescer's newest action", frame.contains("transformFrames.frame("))
    assertTrue(frame.contains("apply.run()"))
    // Release flushes the newest state once, then cancels; teardown cancels.
    val flush = body(view, "private fun flushScheduledTransform(")
    assertTrue(flush.contains("cancelScheduledTransform()"))
    assertTrue(flush.contains("applyTransform()"))
    assertTrue(body(view, "private fun endStroke()").contains("flushScheduledTransform()"))
    assertTrue(body(view, "private fun cancelStroke()").contains("cancelScheduledTransform()"))
    assertTrue(body(view, "fun detach()").contains("cancelScheduledTransform()"))
    assertTrue(body(view, "private fun clearPicture()").contains("cancelScheduledTransform()"))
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

  @Test
  fun theLiftAskIsOneKind44AndOnlyAfterAPinchAboveFit() {
    val view = source(androidView)
    val end = body(view, "private fun endStroke(")
    val settle = end.indexOf("scheduleLiftAsk(settled)")
    assertTrue("endStroke must offer the settled zoom to the lift ask", settle >= 0)
    // Only the pinch branch reaches it: every other mode returns before.
    val pinchOnly = end.indexOf("if (mode != StrokeMode.PINCH)")
    assertTrue("the lift ask must sit after the pinch-only early return", pinchOnly >= 0 && pinchOnly < settle)

    // The ask is the existing kind-44 write and nothing else.
    val run = body(view, "private fun runLiftAsk(")
    assertTrue(run.contains("session.requestPictureKeyframe(grant, presentation)"))
    for (forbidden in listOf("paneDidChange", "changeQuality", "sendViewportChange", "sendInput")) {
      assertFalse("the lift ask must not send $forbidden", run.contains(forbidden))
    }

    // Every way the settle can go stale drops it before it runs.
    for (owner in listOf(
      "private fun cancelStroke(",
      "private fun markPictureHidden(",
      "private fun clearPicture(",
      "fun detach(",
    )) {
      assertTrue("$owner must cancel the pending lift ask", body(view, owner).contains("cancelLiftAsk()"))
    }
    val down = view.indexOf(
      "if (strokeMode == StrokeMode.CANCELLED) return true // latched until every finger lifts",
    )
    assertTrue(down >= 0)
    assertTrue(
      "a new contact must cancel the pending lift ask",
      view.substring(down, view.indexOf("strokeMode = StrokeMode.POINTER", down))
        .contains("cancelLiftAsk()"),
    )
  }
}
