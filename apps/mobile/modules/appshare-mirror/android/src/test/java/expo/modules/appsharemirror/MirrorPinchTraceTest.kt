package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import kotlin.math.abs

/**
 * The gesture-to-render trace for one pinch, composed from the real pure
 * pieces the view drives: [MirrorPinchStroke] -> [MirrorFrameCoalescer] ->
 * [MirrorTransformDriver] -> a counting target (the TextureView seam).
 *
 * The view itself is an ExpoView and cannot run on a plain JVM, so the view
 * wiring is pinned by source audits at the bottom, the way MirrorBaseScaleTest
 * does it. This fixture answers what the per-sample path must never get wrong:
 *
 * - one draw per display frame, of the newest sample (never one per touch
 *   sample, never a stale one), and no draw for a repeated clamped state;
 * - a base change is one draw, and the point under the pane centre stays
 *   under it across Fit<->Fill and across the cover;
 * - the release settle is one draw: the flushed sample state the settle
 *   supersedes in the same turn is never displayed, so applying it first is
 *   pure waste (the old order is modelled next to the fixed one).
 *
 * The allocation bound of the same composition is counted in the JVM harness
 * (tests/MirrorPinchAllocationTest.kt); the source shape that keeps the pinch
 * sample free of objects is audited here.
 */
class MirrorPinchTraceTest {
  private val pane = MirrorGeometry.Size(400.0, 800.0)
  private val picture = MirrorGeometry.Size(1440.0, 900.0)
  private val fitted = MirrorGeometry.fittedSize(pane, picture)
  private val cover = MirrorGeometry.coverZoom(pane, picture)
  private val ceiling = MirrorGeometry.maxZoom(cover)
  private val mid = MirrorGeometry.Point(200.0, 400.0)
  private val density = 3.0f

  /** Counts what reaches the surface: one draw and one invalidate per apply. */
  private class CountingTarget : MirrorTransformTarget {
    var draws = 0
    var invalidates = 0
    var lastScaleX = 0f

    override fun draw(transform: MirrorSurfaceTransform) {
      draws += 1
      lastScaleX = transform.scaleX
    }

    override fun invalidate() {
      invalidates += 1
    }
  }

  /**
   * The view's pinch assembly with the display as an explicit clock: a sample
   * steps the stroke and offers the frame action (gated on a real state
   * change, as the fixed applyPinchSample is); a frame applies the newest
   * state once through the change gate.
   */
  private inner class Trace(
    base: MirrorBaseScale = MirrorBaseScale.FIT,
    startZoom: Double = MirrorGeometry.MIN_ZOOM,
    startPan: MirrorGeometry.Point = MirrorGeometry.Point.ZERO,
  ) {
    val target = CountingTarget()
    private val driver = MirrorTransformDriver(target)
    val stroke = MirrorPinchStroke(
      pane = pane,
      picture = picture,
      ceiling = ceiling,
      startZoom = startZoom,
      startPan = startPan,
      spacing = 100.0,
      mid = mid,
      base = base,
    )

    private val frames = MirrorFrameCoalescer<Runnable>()
    private var token = 0L
    var appliedZoom = startZoom
      private set
    var appliedPanX = startPan.x
      private set
    var appliedPanY = startPan.y
      private set
    private val apply = Runnable { drawApplied() }

    private fun drawApplied() {
      driver.apply(pane, picture, appliedZoom, appliedPanX, appliedPanY, density)
    }

    /** The base floor the settle keeps, as endStroke computes it. */
    val floor: Double
      get() = if (stroke.base == MirrorBaseScale.FILL) cover else MirrorGeometry.MIN_ZOOM

    /** One touch sample: true when it moved the state and offered a frame. */
    fun sample(spacing: Double, at: MirrorGeometry.Point = mid): Boolean {
      if (!stroke.sample(spacing, at.x, at.y)) return false
      val nextZoom = stroke.zoom
      val nextPanX = stroke.panX
      val nextPanY = stroke.panY
      if (nextZoom == appliedZoom && nextPanX == appliedPanX && nextPanY == appliedPanY) {
        return false
      }
      appliedZoom = nextZoom
      appliedPanX = nextPanX
      appliedPanY = nextPanY
      val offered = frames.offer(apply)
      if (offered != null) token = offered
      return true
    }

    /** One display frame: applies the newest sample once. */
    fun frame(): Boolean {
      val action = frames.frame(token) ?: return false
      token = 0L
      action.run()
      return true
    }

    /** A command (Fit/Fill/setZoom) applies its state directly, like sendViewportChange. */
    fun applyExternal(zoom: Double, panX: Double, panY: Double) {
      frames.cancel()
      token = 0L
      appliedZoom = zoom
      appliedPanX = panX
      appliedPanY = panY
      drawApplied()
    }

    /** The fixed release: the settle supersedes the pending sample, applied once. */
    fun releaseSettled(): Double {
      frames.cancel()
      token = 0L
      val settled = MirrorGeometry.settleStroke(stroke.zoom, floor)
      appliedZoom = settled
      val limits = MirrorGeometry.panLimits(pane, fitted, settled)
      appliedPanX = appliedPanX.coerceIn(-limits.x, limits.x)
      appliedPanY = appliedPanY.coerceIn(-limits.y, limits.y)
      drawApplied()
      return settled
    }

    /** The old release: flush the pending sample, then settle it. */
    fun releaseFlushingFirst(): Double {
      frame()
      return releaseSettled()
    }
  }

  // MARK: - One draw per display frame

  @Test
  fun aBurstOfSamplesDrawsOncePerFrameWithTheNewestState() {
    val trace = Trace()
    var spacing = 100.0
    repeat(4) {
      spacing *= 1.1
      assertTrue(trace.sample(spacing))
    }
    // Samples only updated the model: the display has not run yet.
    assertEquals(0, trace.target.draws)
    assertTrue(trace.frame())
    assertEquals(1, trace.target.draws)
    assertEquals(1, trace.target.invalidates)
    // The newest sample is what was drawn, not the first of the burst. For
    // this picture the fitted width equals the pane, so scaleX is the zoom.
    assertEquals(trace.appliedZoom.toFloat(), trace.target.lastScaleX, 1e-6f)
    assertEquals(1.1 * 1.1 * 1.1 * 1.1, trace.stroke.zoom, 1e-12) // one composed step
  }

  @Test
  fun aFrameWithoutANewSampleDrawsNothing() {
    val trace = Trace()
    assertTrue(trace.sample(110.0))
    assertTrue(trace.frame())
    assertEquals(1, trace.target.draws)
    // No sample since: the token is spent, so a second frame is a no-op.
    assertFalse(trace.frame())
    assertEquals(1, trace.target.draws)
    assertEquals(1, trace.target.invalidates)
  }

  @Test
  fun aSampleHeldAtAClampOffersNoFrameAndDrawsNothing() {
    val trace = Trace()
    var spacing = 100.0
    while (trace.stroke.zoom < ceiling - 1e-9) {
      spacing *= 1.5
      trace.sample(spacing)
    }
    trace.frame()
    val atCeiling = trace.target.draws
    // Spreading further at the ceiling repeats the state: the gate refuses it
    // before a frame is posted, so the display has nothing to apply.
    repeat(10) {
      spacing *= 1.2
      assertFalse(trace.sample(spacing))
    }
    assertFalse(trace.frame())
    assertEquals(atCeiling, trace.target.draws)
  }

  // MARK: - The release

  @Test
  fun theReleaseSettlesOnceInsteadOfDrawingThePendingSampleFirst() {
    // 1.01 is inside the 2% low band: the settle goes back to fit.
    val old = Trace()
    assertTrue(old.sample(101.0))
    val beforeOld = old.target.draws
    assertEquals(MirrorGeometry.MIN_ZOOM, old.releaseFlushingFirst(), 0.0)
    assertEquals("flush then settle draws the superseded sample too", beforeOld + 2, old.target.draws)

    val fixed = Trace()
    assertTrue(fixed.sample(101.0))
    val beforeFixed = fixed.target.draws
    assertEquals(MirrorGeometry.MIN_ZOOM, fixed.releaseSettled(), 0.0)
    assertEquals("the settle alone draws the final state once", beforeFixed + 1, fixed.target.draws)
  }

  @Test
  fun aReleaseOutsideTheBandDrawsTheFinalSampleOnce() {
    val trace = Trace()
    var spacing = 100.0
    repeat(5) {
      spacing *= 1.1
      trace.sample(spacing)
    }
    trace.frame()
    val drawn = trace.target.draws
    // The settle keeps the zoom (1.1^5 is past the band): the final frame is
    // already shown, so the release adds no drawing at all.
    val settled = trace.releaseSettled()
    assertEquals(trace.stroke.zoom, settled, 0.0)
    assertEquals(drawn, trace.target.draws)
  }

  // MARK: - Base changes and the anchor

  @Test
  fun aBaseChangeDrawsOnceAndKeepsThePointUnderTheCentre() {
    val trace = Trace(startZoom = 2.0, startPan = MirrorGeometry.Point(100.0, 0.0))
    trace.frame()
    val before = trace.target.draws
    val fractionBefore = MirrorGeometry.frameFraction(
      mid, pane, picture, 2.0, MirrorGeometry.Point(trace.appliedPanX, trace.appliedPanY),
    )!!
    // Fill: setZoom(cover, anchor: nil) steps about the pane centre.
    val step = MirrorGeometry.pinchStep(
      zoom = 2.0,
      pan = MirrorGeometry.Point(trace.appliedPanX, trace.appliedPanY),
      pane = pane,
      fitted = fitted,
      maxZoom = ceiling,
      from = mid,
      to = mid,
      factor = cover / 2.0,
    )
    trace.applyExternal(step.zoom, step.pan.x, step.pan.y)
    assertEquals("one base change is one drawing", before + 1, trace.target.draws)
    val fractionAfter = MirrorGeometry.frameFraction(
      mid, pane, picture, step.zoom, MirrorGeometry.Point(step.pan.x, step.pan.y),
    )!!
    assertEquals("anchor x across the base change", fractionBefore.x, fractionAfter.x, 1e-12)
    assertEquals("anchor y across the base change", fractionBefore.y, fractionAfter.y, 1e-12)
    // The same state again: nothing redraws.
    trace.applyExternal(step.zoom, step.pan.x, step.pan.y)
    assertEquals(before + 1, trace.target.draws)
  }

  @Test
  fun crossingTheCoverDrawsOnePerDistinctStateAndKeepsTheAnchor() {
    val trace = Trace()
    var spacing = 100.0
    var crossed = false
    var frames = 0
    // The fingers drift while they spread, so the pan is live and the anchor
    // is a real coordinate, not the pane centre by construction. For this
    // wide picture the x axis opens at once and the y axis only past the
    // cover, where the drawn picture first fills the pane.
    var finger = mid
    var lastFraction: MirrorGeometry.Point? = null
    var lastUnclampedX = false
    var lastUnclampedY = false
    var keptAfterCover = 0
    repeat(120) {
      spacing *= 1.03
      finger = MirrorGeometry.Point(finger.x + 1.0, finger.y + 1.0)
      if (trace.sample(spacing, finger)) {
        assertTrue(trace.frame())
        frames += 1
        val limits = MirrorGeometry.panLimits(pane, fitted, trace.appliedZoom)
        val pan = MirrorGeometry.Point(trace.appliedPanX, trace.appliedPanY)
        val fraction = MirrorGeometry.frameFraction(finger, pane, picture, trace.appliedZoom, pan)!!
        // At a limit the anchor cannot hold: the picture edge is already at
        // the pane edge. Everywhere else the point under the fingers is the
        // one that was under them on the previous sample.
        val unclampedX = abs(pan.x) < limits.x - 1e-9
        val unclampedY = abs(pan.y) < limits.y - 1e-9
        val before = lastFraction
        if (before != null) {
          if (lastUnclampedX && unclampedX) {
            assertEquals("anchor x under the fingers", before.x, fraction.x, 1e-12)
          }
          if (lastUnclampedY && unclampedY) {
            assertEquals("anchor y under the fingers", before.y, fraction.y, 1e-12)
            if (trace.appliedZoom > cover) keptAfterCover += 1
          }
        }
        lastFraction = fraction
        lastUnclampedX = unclampedX
        lastUnclampedY = unclampedY
      }
      if (trace.stroke.zoom >= cover) crossed = true
    }
    assertTrue("the walk must cross the cover", crossed)
    assertTrue(trace.stroke.zoom > cover)
    // The cover is where the y axis opens: past it the finger point is kept.
    assertTrue("the opened y axis must keep the anchor", keptAfterCover > 10)
    // Exactly one draw per distinct applied state: the crossing adds none.
    assertEquals(frames, trace.target.draws)
    assertEquals(trace.target.draws, trace.target.invalidates)
  }

  // MARK: - The view's contract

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
      if (File(dir, "src/main/java/expo/modules/appsharemirror/AppShareMirrorView.kt").isFile) {
        return dir.parentFile
      }
      dir = dir.parentFile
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
  fun theSampleWritesPrimitivesAndStopsAtAnUnchangedState() {
    val sample = body(source(androidView), "private fun applyPinchSample(")
    assertTrue("the sample writes the zoom", sample.contains("zoom = nextZoom"))
    assertTrue("the sample writes the pan x", sample.contains("panX = nextPanX"))
    assertTrue("the sample writes the pan y", sample.contains("panY = nextPanY"))
    assertFalse("the sample must build no Point", sample.contains("Point("))
    val gate = sample.indexOf("if (nextZoom == zoom && nextPanX == panX && nextPanY == panY) return")
    assertTrue("the sample must stop at a repeated state", gate >= 0)
    assertTrue("the gate must run before the frame is scheduled", gate < sample.indexOf("scheduleTransform()"))
  }

  @Test
  fun thePinchReleaseDoesNotFlushTheSupersededSampleFirst() {
    val end = body(source(androidView), "private fun endStroke()")
    assertEquals(1, Regex("flushScheduledTransform\\(").findAll(end).count())
    val flushLine = end.lineSequence().first { it.contains("flushScheduledTransform()") }
    assertTrue(
      "only a non-pinch release flushes; a pinch applies its settle once: $flushLine",
      flushLine.contains("mode != StrokeMode.PINCH"),
    )
    // The settle path is the one apply: sendViewportChange cancels the pending
    // frame and draws the final state.
    assertTrue(end.contains("sendViewportChange()"))
  }

  @Test
  fun aBaseChangeAppliesOneTransform() {
    val view = source(androidView)
    for (command in listOf("fun fill(", "fun fit(", "fun setZoom(")) {
      val commandBody = body(view, command)
      assertEquals(
        "$command must route through the one target path",
        1,
        Regex("moveZoomTo\\(").findAll(commandBody).count(),
      )
      assertFalse("$command must not apply directly", commandBody.contains("applyTransform"))
      assertFalse("$command must not emit directly", commandBody.contains("sendViewportChange"))
    }
    val move = body(view, "private fun moveZoomTo(")
    assertEquals(1, Regex("sendViewportChange\\(\\)").findAll(move).count())
    assertFalse("moveZoomTo must not apply a frame transform", move.contains("applyTransform"))
  }
}
