package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.random.Random

/**
 * The pinch gesture's pure side: two-finger classification, the focal anchor
 * through the fit/cover/ceiling clamps, staggered finger landings and
 * reversal.
 *
 * The view owns MotionEvent dispatch and the wire; [MirrorTwoFingerGesture]
 * and [MirrorPinchStroke] are the real production classes it delegates to.
 * The view itself is an ExpoView and cannot be instantiated on a plain JVM,
 * so the last two tests audit the exact view functions as source contracts,
 * the way MirrorTransformGenerationTest does.
 */
class MirrorPinchGestureTest {
  private val pane = MirrorGeometry.Size(400.0, 800.0)
  /** Wide picture: cover 3.2, ceiling 16. */
  private val picture = MirrorGeometry.Size(1440.0, 900.0)
  private val fitted = MirrorGeometry.fittedSize(pane, picture)
  private val ceiling = MirrorGeometry.maxZoom(MirrorGeometry.coverZoom(pane, picture))
  private val slop = 8.0
  private val mid = MirrorGeometry.Point(200.0, 400.0)

  private fun stroke(
    startZoom: Double = MirrorGeometry.MIN_ZOOM,
    startPan: MirrorGeometry.Point = MirrorGeometry.Point.ZERO,
    spacing: Double = 100.0,
    at: MirrorGeometry.Point = mid,
  ) = MirrorPinchStroke(pane, picture, ceiling, startZoom, startPan, spacing, at)

  // MARK: - Classification

  @Test
  fun aPinchPastTheSlopClassifiesOnItsFirstDecisiveSample() {
    val gesture = MirrorTwoFingerGesture(slop, pinchEnabled = true)
    gesture.rebaseline(100.0, MirrorGeometry.Point(200.0, 400.0))
    // Below the slop on both signals: nothing is locked yet.
    assertEquals(
      MirrorTwoFingerGesture.Mode.UNDECIDED,
      gesture.sample(104.0, MirrorGeometry.Point(203.0, 400.0)),
    )
    // 12 dp of spread against 3 dp of midpoint: a pinch.
    assertEquals(
      MirrorTwoFingerGesture.Mode.PINCH,
      gesture.sample(112.0, MirrorGeometry.Point(203.0, 400.0)),
    )
  }

  @Test
  fun aPanPastTheSlopClassifiesAsScroll() {
    val gesture = MirrorTwoFingerGesture(slop, pinchEnabled = true)
    gesture.rebaseline(100.0, MirrorGeometry.Point(200.0, 400.0))
    assertEquals(
      MirrorTwoFingerGesture.Mode.SCROLL,
      gesture.sample(100.0, MirrorGeometry.Point(260.0, 400.0)),
    )
  }

  @Test
  fun anAmbiguousFirstMoveWaitsInsteadOfLockingTheStroke() {
    val gesture = MirrorTwoFingerGesture(slop, pinchEnabled = true)
    gesture.rebaseline(100.0, MirrorGeometry.Point(200.0, 400.0))
    // 11 dp of spread against 12 dp of midpoint: neither signal dominates,
    // so the first (noisiest) sample must not decide.
    assertEquals(
      MirrorTwoFingerGesture.Mode.UNDECIDED,
      gesture.sample(111.0, MirrorGeometry.Point(212.0, 400.0)),
    )
    // The next sample is a clear pinch; the earlier ambiguity is not a lock.
    assertEquals(
      MirrorTwoFingerGesture.Mode.PINCH,
      gesture.sample(140.0, MirrorGeometry.Point(214.0, 400.0)),
    )
  }

  @Test
  fun aDecidedModeNeverChanges() {
    val gesture = MirrorTwoFingerGesture(slop, pinchEnabled = true)
    gesture.rebaseline(100.0, MirrorGeometry.Point(200.0, 400.0))
    assertEquals(
      MirrorTwoFingerGesture.Mode.PINCH,
      gesture.sample(160.0, MirrorGeometry.Point(200.0, 400.0)),
    )
    // A pure pan afterwards is still the same stroke: no reclassification.
    assertEquals(
      MirrorTwoFingerGesture.Mode.PINCH,
      gesture.sample(160.0, MirrorGeometry.Point(400.0, 400.0)),
    )
    // A re-landing re-baselines but never reopens a decided stroke. The
    // spacing is unchanged while the midpoint moves far: a reopened
    // classifier would classify this as scroll, so PINCH proves the lock.
    gesture.rebaseline(160.0, MirrorGeometry.Point(400.0, 400.0))
    assertEquals(
      MirrorTwoFingerGesture.Mode.PINCH,
      gesture.sample(160.0, MirrorGeometry.Point(200.0, 400.0)),
    )
  }

  @Test
  fun aZeroMotionFirstMoveDoesNotLockTheStroke() {
    val gesture = MirrorTwoFingerGesture(slop, pinchEnabled = true)
    gesture.rebaseline(100.0, MirrorGeometry.Point(200.0, 400.0))
    // A first move with no displacement at all must not decide either.
    assertEquals(
      MirrorTwoFingerGesture.Mode.UNDECIDED,
      gesture.sample(100.0, MirrorGeometry.Point(200.0, 400.0)),
    )
    // The later clear pinch still classifies.
    assertEquals(
      MirrorTwoFingerGesture.Mode.PINCH,
      gesture.sample(160.0, MirrorGeometry.Point(200.0, 400.0)),
    )
  }

  @Test
  fun aScrollStaysScrollWhenTheFingersThenSpread() {
    val gesture = MirrorTwoFingerGesture(slop, pinchEnabled = true)
    gesture.rebaseline(100.0, MirrorGeometry.Point(200.0, 400.0))
    assertEquals(
      MirrorTwoFingerGesture.Mode.SCROLL,
      gesture.sample(100.0, MirrorGeometry.Point(260.0, 400.0)),
    )
    assertEquals(
      MirrorTwoFingerGesture.Mode.SCROLL,
      gesture.sample(400.0, MirrorGeometry.Point(260.0, 400.0)),
    )
  }

  @Test
  fun aPinchDisabledStrokeIsScroll() {
    val gesture = MirrorTwoFingerGesture(slop, pinchEnabled = false)
    gesture.rebaseline(100.0, MirrorGeometry.Point(200.0, 400.0))
    assertEquals(
      MirrorTwoFingerGesture.Mode.SCROLL,
      gesture.sample(140.0, MirrorGeometry.Point(200.0, 400.0)),
    )
  }

  @Test
  fun anAmbiguousStrokeStillDecidesAfterEnoughTravel() {
    val gesture = MirrorTwoFingerGesture(slop, pinchEnabled = true)
    gesture.rebaseline(100.0, MirrorGeometry.Point(200.0, 400.0))
    var mode = MirrorTwoFingerGesture.Mode.UNDECIDED
    // Midpoint and spread grow together, 10 dp at a time: never dominant.
    for (step in 1..3) {
      mode = gesture.sample(100.0 + step * 10, MirrorGeometry.Point(200.0 + step * 10, 400.0))
      if (step * 10 < slop * MirrorTwoFingerGesture.AMBIGUITY_TRAVEL) {
        assertEquals("step $step must still wait", MirrorTwoFingerGesture.Mode.UNDECIDED, mode)
      }
    }
    // 30 dp of travel is past the wait; a tie stays the Mac's scroll.
    assertEquals(MirrorTwoFingerGesture.Mode.SCROLL, mode)
  }

  @Test
  fun aFingerReLandingMeasuresFromTheNewFingers() {
    val gesture = MirrorTwoFingerGesture(slop, pinchEnabled = true)
    gesture.rebaseline(100.0, MirrorGeometry.Point(200.0, 400.0))
    assertEquals(
      MirrorTwoFingerGesture.Mode.UNDECIDED,
      gesture.sample(104.0, MirrorGeometry.Point(203.0, 400.0)),
    )
    // A finger lifted and landed elsewhere: the old baseline is gone.
    gesture.rebaseline(150.0, MirrorGeometry.Point(300.0, 300.0))
    assertEquals(
      MirrorTwoFingerGesture.Mode.UNDECIDED,
      gesture.sample(154.0, MirrorGeometry.Point(302.0, 300.0)),
    )
    assertEquals(
      MirrorTwoFingerGesture.Mode.PINCH,
      gesture.sample(200.0, MirrorGeometry.Point(300.0, 300.0)),
    )
  }

  @Test
  fun reversalAfterClassificationStaysPinch() {
    val gesture = MirrorTwoFingerGesture(slop, pinchEnabled = true)
    gesture.rebaseline(100.0, MirrorGeometry.Point(200.0, 400.0))
    assertEquals(
      MirrorTwoFingerGesture.Mode.PINCH,
      gesture.sample(160.0, MirrorGeometry.Point(200.0, 400.0)),
    )
    // Fingers close past the landing spacing: still the same pinch, now out.
    assertEquals(
      MirrorTwoFingerGesture.Mode.PINCH,
      gesture.sample(40.0, MirrorGeometry.Point(200.0, 400.0)),
    )
  }

  // MARK: - Focal anchor

  private fun fractionUnder(
    point: MirrorGeometry.Point,
    zoom: Double,
    pan: MirrorGeometry.Point,
  ): MirrorGeometry.Point = MirrorGeometry.frameFraction(point, pane, picture, zoom, pan)!!

  private fun panePointOf(
    fraction: MirrorGeometry.Point,
    zoom: Double,
    pan: MirrorGeometry.Point,
  ): MirrorGeometry.Point {
    val drawnWidth = fitted.width * zoom
    val drawnHeight = fitted.height * zoom
    val left = pane.width / 2 - drawnWidth / 2 + pan.x
    val top = pane.height / 2 - drawnHeight / 2 + pan.y
    return MirrorGeometry.Point(
      left + fraction.x * drawnWidth,
      top + fraction.y * drawnHeight,
    )
  }

  /** At a limit the anchor cannot hold: the picture edge is already at the pane edge. */
  private fun holdsAnchor(zoom: Double, pan: MirrorGeometry.Point): Boolean {
    if (zoom <= MirrorGeometry.MIN_ZOOM + 1e-9 || zoom >= ceiling - 1e-9) return false
    val limit = MirrorGeometry.panLimits(pane, fitted, zoom)
    return abs(pan.x) < limit.x - 1e-9 && abs(pan.y) < limit.y - 1e-9
  }

  @Test
  fun theAnchorStaysUnderTheFingersForEveryUnclampedStep() {
    val random = Random(20261214)
    repeat(40) {
      val startZoom = 1.0 + random.nextDouble() * 4
      val startLimit = MirrorGeometry.panLimits(pane, fitted, startZoom)
      val startPan = MirrorGeometry.Point(
        (random.nextDouble() * 2 - 1) * startLimit.x,
        (random.nextDouble() * 2 - 1) * startLimit.y,
      )
      val stroke = stroke(startZoom, startPan, spacing = 80.0, at = MirrorGeometry.Point(120.0, 300.0))
      var spacing = 80.0
      var at = MirrorGeometry.Point(120.0, 300.0)
      var from = at
      var beforeZoom = stroke.zoom
      var beforePan = stroke.pan
      repeat(60) { step ->
        spacing = (spacing * (1.0 + (random.nextDouble() - 0.5) * 0.08)).coerceIn(10.0, 900.0)
        at = MirrorGeometry.Point(
          (at.x + (random.nextDouble() - 0.5) * 30).coerceIn(0.0, pane.width),
          (at.y + (random.nextDouble() - 0.5) * 30).coerceIn(0.0, pane.height),
        )
        assertTrue(stroke.sample(spacing, at))
        if (holdsAnchor(beforeZoom, beforePan) && holdsAnchor(stroke.zoom, stroke.pan)) {
          // The step anchors the picture point that was under the previous
          // midpoint onto the new one.
          val fraction = fractionUnder(from, beforeZoom, beforePan)
          val under = panePointOf(fraction, stroke.zoom, stroke.pan)
          assertEquals("step $step x", at.x, under.x, 1e-6)
          assertEquals("step $step y", at.y, under.y, 1e-6)
        }
        beforeZoom = stroke.zoom
        beforePan = stroke.pan
        from = at
      }
      // Whatever the path, the state stays inside the documented range.
      assertTrue(stroke.zoom >= MirrorGeometry.MIN_ZOOM && stroke.zoom <= ceiling)
      val limit = MirrorGeometry.panLimits(pane, fitted, stroke.zoom)
      assertTrue(abs(stroke.pan.x) <= limit.x + 1e-9)
      assertTrue(abs(stroke.pan.y) <= limit.y + 1e-9)
    }
  }

  // MARK: - Clamp transitions

  @Test
  fun atTheCeilingFurtherSpreadHoldsAndReversalLeavesAtOnce() {
    val stroke = stroke()
    var spacing = 100.0
    var previous = stroke.zoom
    while (stroke.zoom < ceiling - 1e-9 && spacing < 100_000.0) {
      spacing += 20.0
      assertTrue(stroke.sample(spacing, mid))
      assertTrue("zoom never falls while spreading", stroke.zoom >= previous - 1e-12)
      previous = stroke.zoom
    }
    assertEquals(ceiling, stroke.zoom, 1e-9)
    // More spread at the ceiling changes nothing.
    assertTrue(stroke.sample(spacing + 100.0, mid))
    assertEquals(ceiling, stroke.zoom, 1e-9)
    // Reversal leaves the ceiling on the very next sample: no dead zone.
    assertTrue(stroke.sample(spacing, mid))
    assertTrue(stroke.zoom < ceiling)
  }

  @Test
  fun atTheFloorThePanIsZeroAndReversalGrowsAtOnce() {
    val at = MirrorGeometry.Point(320.0, 620.0)
    val stroke = stroke(spacing = 200.0, at = at)
    assertTrue(stroke.sample(500.0, at))
    assertTrue(stroke.zoom > 2.0)
    assertTrue(stroke.pan.x != 0.0 || stroke.pan.y != 0.0)
    // Back below the landing spacing: the floor, centred.
    assertTrue(stroke.sample(10.0, at))
    assertEquals(MirrorGeometry.MIN_ZOOM, stroke.zoom, 0.0)
    assertEquals(0.0, stroke.pan.x, 0.0)
    assertEquals(0.0, stroke.pan.y, 0.0)
    // Reversal grows immediately.
    assertTrue(stroke.sample(30.0, at))
    assertTrue(stroke.zoom > MirrorGeometry.MIN_ZOOM)
  }

  @Test
  fun crossingTheCoverTransitionHasNoJump() {
    // Tall pane, wide picture: the vertical pan only opens once the picture
    // covers the pane, the horizontal one before that.
    val cover = MirrorGeometry.coverZoom(pane, picture)
    val stroke = stroke(spacing = 60.0, at = MirrorGeometry.Point(160.0, 260.0))
    var spacing = 60.0
    var previousZoom = stroke.zoom
    var previousPan = stroke.pan
    var crossed = false
    repeat(200) {
      spacing *= 1.02
      assertTrue(stroke.sample(spacing, MirrorGeometry.Point(160.0, 260.0)))
      val zoomJump = abs(stroke.zoom - previousZoom)
      val panJump = hypot(stroke.pan.x - previousPan.x, stroke.pan.y - previousPan.y)
      // One small finger step moves the picture by a bounded amount: no
      // discontinuity when a limit opens or closes.
      assertTrue("zoom jump $zoomJump", zoomJump <= previousZoom * 0.03)
      assertTrue("pan jump $panJump", panJump <= 30.0)
      if (previousZoom < cover && stroke.zoom >= cover) crossed = true
      // On the letterbox axis the picture stays centred below the cover.
      if (stroke.zoom < cover) {
        val limit = MirrorGeometry.panLimits(pane, fitted, stroke.zoom)
        if (limit.y == 0.0) assertEquals(0.0, stroke.pan.y, 1e-12)
      }
      previousZoom = stroke.zoom
      previousPan = stroke.pan
    }
    assertTrue("the sequence must cross the cover", crossed)
    assertEquals(ceiling, stroke.zoom, 1e-9)
  }

  @Test
  fun theAppliedStateIsAlreadyWhatTheViewportReports() {
    // currentViewport() clamps zoom and pan again before reporting. A pinch
    // state must already be inside, or the picture (the raw state) and the
    // geometry JavaScript hears (the clamped one) disagree.
    val random = Random(1214)
    val stroke = stroke()
    var spacing = 100.0
    var at = MirrorGeometry.Point(260.0, 520.0)
    repeat(400) {
      spacing = (spacing * (1.0 + (random.nextDouble() - 0.5) * 0.2)).coerceIn(5.0, 2000.0)
      at = MirrorGeometry.Point(
        (at.x + (random.nextDouble() - 0.5) * 50).coerceIn(0.0, pane.width),
        (at.y + (random.nextDouble() - 0.5) * 50).coerceIn(0.0, pane.height),
      )
      assertTrue(stroke.sample(spacing, at))
      assertEquals(stroke.zoom, MirrorGeometry.clampZoom(stroke.zoom, ceiling), 0.0)
      val limit = MirrorGeometry.panLimits(pane, fitted, stroke.zoom)
      assertEquals(stroke.pan, MirrorGeometry.clampPan(stroke.pan, limit))
    }
  }

  @Test
  fun theLiftSettleNeverMovesAgainstTheFingersOrPastItsBand() {
    val cover = MirrorGeometry.coverZoom(pane, picture)
    val zooms = listOf(
      MirrorGeometry.MIN_ZOOM, 1.005, 1.019, 1.02, 1.5, cover - 1e-9, cover,
      cover * 1.01, cover * 1.019, cover * 1.02, ceiling,
    )
    for (zoom in zooms) {
      val settled = MirrorGeometry.settleZoom(zoom, cover)
      assertTrue("settle grew $zoom -> $settled", settled <= zoom + 1e-12)
      assertTrue(
        "settle left its band $zoom -> $settled",
        settled >= zoom * (1.0 - MirrorGeometry.PINCH_SETTLE) - 1e-12,
      )
      assertTrue(settled >= MirrorGeometry.MIN_ZOOM && settled <= ceiling + 1e-12)
    }
  }

  @Test
  fun aSetAboutAnAnchorKeepsThatPointStill() {
    // Fit/Fill/zoomBy are a pinch whose midpoint never moves (§5.4). Above
    // the cover both axes can pan, so the anchor is expected to hold.
    val at = MirrorGeometry.Point(150.0, 350.0)
    val startZoom = 4.0
    val startPan = MirrorGeometry.Point(20.0, 10.0)
    val step = MirrorGeometry.pinchStep(
      zoom = startZoom, pan = startPan, pane = pane, fitted = fitted, maxZoom = ceiling,
      from = at, to = at, factor = 1.2,
    )
    assertTrue(step.zoom > startZoom)
    val limit = MirrorGeometry.panLimits(pane, fitted, step.zoom)
    assertTrue(abs(step.pan.x) < limit.x && abs(step.pan.y) < limit.y)
    val fraction = fractionUnder(at, startZoom, startPan)
    val under = panePointOf(fraction, step.zoom, step.pan)
    assertEquals(at.x, under.x, 1e-6)
    assertEquals(at.y, under.y, 1e-6)
  }

  // MARK: - Staggered fingers and reversal

  @Test
  fun aReLandingDoesNotReplayTheEarlierSpread() {
    val stroke = stroke()
    assertTrue(stroke.sample(150.0, mid))
    val zoom = stroke.zoom
    val pan = stroke.pan
    assertTrue(zoom > 1.0)
    // One finger lifted and landed: the pinch re-baselines on the new fingers.
    stroke.rebaseline(150.0, MirrorGeometry.Point(260.0, 500.0))
    assertTrue(stroke.sample(150.0, MirrorGeometry.Point(260.0, 500.0)))
    assertEquals(zoom, stroke.zoom, 1e-12)
    assertEquals(pan.x, stroke.pan.x, 1e-12)
    assertEquals(pan.y, stroke.pan.y, 1e-12)
  }

  @Test
  fun closingBackToTheLandingSpacingReturnsToFit() {
    val stroke = stroke()
    assertTrue(stroke.sample(200.0, mid))
    assertTrue(stroke.sample(400.0, mid))
    assertTrue(stroke.zoom > 3.0)
    assertTrue(stroke.sample(200.0, mid))
    assertTrue(stroke.sample(100.0, mid))
    // The steps compose exactly while unclamped: the landing spacing is fit.
    assertEquals(MirrorGeometry.MIN_ZOOM, stroke.zoom, 1e-9)
    assertEquals(0.0, stroke.pan.x, 1e-9)
    assertEquals(0.0, stroke.pan.y, 1e-9)
    // And never below it.
    assertTrue(stroke.sample(40.0, mid))
    assertEquals(MirrorGeometry.MIN_ZOOM, stroke.zoom, 0.0)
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
      // Gradle runs the module's unit tests with its android/ directory as cwd.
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
  fun theViewKeepsItsGestureStreamFromAncestorIntercepts() {
    val touch = body(source(androidView), "override fun onTouchEvent(")
    assertTrue(
      "onTouchEvent must disallow ancestor interception when the stream starts, " +
        "or a parent can steal the pinch mid-stroke",
      touch.contains("requestDisallowInterceptTouchEvent(true)"),
    )
    assertTrue(
      "onTouchEvent must release the intercept lock when the stream ends",
      touch.contains("requestDisallowInterceptTouchEvent(false)"),
    )
  }

  @Test
  fun theViewClassifiesThroughThePureGesture() {
    val classify = body(source(androidView), "private fun classifyTwoFinger(")
    assertTrue(
      "classifyTwoFinger must consult MirrorTwoFingerGesture so an ambiguous " +
        "first sample cannot lock the stroke",
      classify.contains("twoFinger?.sample("),
    )
  }

  @Test
  fun thePinchSendsNoRemoteInputAndChangesNoResolution() {
    val view = source(androidView)
    for (signature in listOf(
      "private fun startPinch(",
      "private fun applyPinchEvent(",
      "private fun applyPinchSample(",
    )) {
      val member = body(view, signature)
      for (forbidden in listOf(
        "MirrorInput", ".send(", "scroll(", "sendControlScroll", "sendTwoFingerScroll",
        "paneDidChange", "beginControlStroke", "session.",
      )) {
        assertFalse("$signature must stay local: found $forbidden", member.contains(forbidden))
      }
    }
  }
}
