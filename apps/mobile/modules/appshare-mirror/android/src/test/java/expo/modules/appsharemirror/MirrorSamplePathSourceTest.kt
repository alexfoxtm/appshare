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

  /**
   * The runtime allocation bound needs ThreadMXBean and runs in the JVM
   * harness (tests/run-android.sh, tests/MirrorPinchAllocationTest.kt). Here
   * the shape is what can be checked: every per-sample write goes into state
   * created once, never into a fresh object.
   */
  @Test
  fun thePerSamplePathWritesIntoReusedState() {
    val pinch = source("android/src/main/java/expo/modules/appsharemirror/MirrorPinch.kt")
    assertTrue(pinch.contains("private val cursor = MirrorFocalZoom.Cursor()"))
    val sample = body(pinch, "fun sample(spacing: Double, midX: Double, midY: Double)")
    assertTrue("the sample must write into the reused cursor", sample.contains("out = cursor"))
    assertTrue("the sample must step through the focal model", sample.contains("stepInto("))
    for (allocation in listOf(
      "ZoomState(", "Point(", "Size(", "pinchStep(", "pinchStepInto(", "listOf(", "mutableListOf(",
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
    val view = source(androidView)
    val request = body(surface, "fun requestHighRefresh(")
    assertTrue(request.contains("texture.setRequestedFrameRate("))
    assertTrue(request.contains("VANILLA_ICE_CREAM"))
    // The panel hint is a local compositor vote: it never sends a viewport.
    assertFalse(request.contains("paneDidChange"))

    val stream = body(view, "fun sendStreamPreferences(")
    assertTrue(stream.contains("MirrorStreamPreferences.resolve("))
    assertTrue(stream.contains("maxFrameRate, maxStreamLongEdge, display?.refreshRate"))
    assertTrue(stream.contains("session.paneDidChange(pane, preferences, localCursor = true)"))
    // The stream preference never sets a local compositor hint.
    assertFalse(view.contains("REQUESTED_FRAME_RATE"))
    assertFalse(view.contains("setRequestedFrameRate"))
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

  /**
   * The kind-44 floor belongs to the writer, not to either asker: one gated
   * write in the session, and both the decoder's recovery and the pinch lift
   * name themselves when they ask.
   */
  @Test
  fun theKind44WriterIsOneFloorSharedByRecoveryAndLift() {
    val session = source("android/src/main/java/expo/modules/appsharemirror/MirrorSession.kt")
    assertEquals(
      "one kind-44 write in the session",
      1, Regex("MirrorWireKind\\.KEYFRAME_REQUEST").findAll(session).count(),
    )
    val request = body(session, "internal fun requestPictureKeyframe(")
    assertTrue("the ask must go through the shared floor", request.contains("keyframeThrottle.offer("))
    assertFalse("the ask path never writes kind 44 directly", request.contains("enqueueWriteLocked"))
    val write = body(session, "private fun writePictureKeyframeLocked(")
    assertTrue(write.contains("enqueueWriteLocked(MirrorWireKind.KEYFRAME_REQUEST"))

    val binding = source("android/src/main/java/expo/modules/appsharemirror/MirrorPictureBinding.kt")
    assertTrue(
      "decoder recovery must ask as recovery",
      binding.contains("session.requestPictureKeyframe(grant, it, MirrorKeyframeReason.RECOVERY)"),
    )
    val view = source(androidView)
    assertTrue(
      "the pinch lift must ask as lift",
      body(view, "private fun runLiftAsk(").contains(
        "session.requestPictureKeyframe(grant, presentation, MirrorKeyframeReason.LIFT)",
      ),
    )
  }

  @Test
  fun aPendingDensityChangeBlocksOldAndNewInputUntilLayout() {
    val view = source(androidView)
    val refresh = body(view, "private fun refreshDensity(")
    val defer = refresh.indexOf("if (isLayoutRequested)")
    assertTrue(defer > 0)
    for (cancel in listOf("cancelStroke()", "discardTrackpad()", "cancelLiftAsk()")) {
      assertTrue(refresh.indexOf(cancel) in 0 until defer)
    }
    val touch = body(view, "override fun onTouchEvent(")
    assertTrue(touch.indexOf("if (densityChanged)") in 0 until touch.indexOf("handleTrackpad("))
    assertTrue(body(view, "override fun onGenericMotionEvent(").contains("if (densityChanged) return true"))
    assertTrue(refresh.contains("updateDisplayMetrics(width, height)"))
    val metrics = body(view, "private fun updateDisplayMetrics(")
    assertTrue(metrics.contains("width / current.toDouble()"))
    assertTrue(metrics.contains("else if (redraw)"))
  }

  /** A dropped file is opened natively inside the drop: JavaScript hears only its token. */
  @Test
  fun aDroppedFileCrossesOnlyItsTokenNeverItsUri() {
    val view = source(androidView)
    val drop = body(view, "private fun dropFiles(")
    assertTrue(drop.contains("AndroidHomeFileSource.open(context, Uri.parse(uri))"))
    assertTrue(drop.contains("onDropFiles(mapOf(\"token\" to token))"))
    for (leak in listOf("\"uri\"", "\"uris\"", "\"path\"", "\"name\"", "\"names\"")) {
      assertFalse("a drop must not hand JavaScript $leak", drop.contains(leak))
    }
  }

  /**
   * The drop's read grant belongs to the Activity, not to the view: a
   * cross-app drag is readable only after it is requested, and a file drag
   * that opens nothing must say so instead of looking dropped on the floor.
   */
  @Test
  fun aDropKeepsItsGrantBeforeOpeningAndReportsAnEmptyOpen() {
    val view = source(androidView)
    val drop = body(view, "private fun dropFiles(")
    val grant = drop.indexOf("requestDragAndDropPermissions(event)")
    val open = drop.indexOf("AndroidHomeFileSource.open(")
    assertTrue("the drop must request the URI grant", grant >= 0)
    assertTrue("the grant must be requested before any open", open > grant)
    assertTrue(
      "a file drag that opens nothing must report it",
      drop.contains("onDropFiles(mapOf(\"failed\" to true))"),
    )
  }

  /**
   * The app switcher never keeps a Mac picture: both native Mac surfaces hold
   * one shared Recents protection, and Android 13+ hides only the Recents
   * picture so the person's own screenshots keep working.
   */
  @Test
  fun bothMacSurfacesHoldTheRecentsProtectionTogether() {
    val view = source(androidView)
    assertTrue(body(view, "override fun onAttachedToWindow()").contains("protectRecents()"))
    assertTrue(body(view, "override fun onDetachedFromWindow()").contains("unprotectRecents()"))
    assertTrue(body(view, "private fun protectRecents()").contains("RecentsProtection.acquire("))

    val terminal = source("android/src/main/java/expo/modules/appsharemirror/HomeTerminalView.kt")
    assertTrue(body(terminal, "private fun protect()").contains("RecentsProtection.acquire("))
    assertTrue(body(terminal, "private fun unprotect()").contains("recentsHold?.release()"))

    val protection = source("android/src/main/java/expo/modules/appsharemirror/RecentsProtection.kt")
    val protect = body(protection, "private fun protect(")
    assertTrue(
      "13+ hides only the Recents picture; FLAG_SECURE is the fallback",
      protect.indexOf("setRecentsScreenshotEnabled(false)") in
        0 until protect.indexOf("FLAG_SECURE"),
    )
    // One Activity-wide count: the last share restores, never the first.
    val release = body(protection, "fun release()")
    assertTrue(release.contains("entry.count -= 1"))
    assertTrue(
      "a remaining share keeps the protection",
      release.indexOf("if (entry.count > 0) return") in
        0 until release.indexOf("setRecentsScreenshotEnabled(true)"),
    )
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
