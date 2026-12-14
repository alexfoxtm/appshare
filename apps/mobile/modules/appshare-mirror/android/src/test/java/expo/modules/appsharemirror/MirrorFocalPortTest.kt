package expo.modules.appsharemirror

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import kotlin.math.abs
import kotlin.random.Random

/**
 * The focal-zoom port: the Android pinch stroke now steps through
 * [MirrorFocalZoom] instead of [MirrorGeometry.pinchStepInto].
 *
 * - [stepIntoMatchesStepOnEveryInput] pins the allocation-free per-sample
 *   entry to the reviewed allocating [MirrorFocalZoom.step], bit for bit.
 * - [theStrokeUsesTheFocalModel] drives the real stroke the view owns in
 *   lockstep with the model: same samples, same states.
 * - [theFocalPointStaysUnderTheFingersThroughTheViewComposition] shows the
 *   focal point fixed through the view's own transform composition
 *   (stroke state mapped with [MirrorGeometry.frameFraction]).
 * - [baseScaleChangesDoNotAlterGestureZoom] shows fit/fill living only in
 *   the base scale: the gesture multiplies, never toggles it.
 * - [inverseMatchesFrameFraction] is why the tap/click paths were NOT
 *   rewired: [MirrorFocalZoom.inverse] and the [MirrorGeometry.frameFraction]
 *   the view converts touches with are the same mapping, null for null.
 *   Only the frameFraction spelling carries the edge-tolerance and
 *   interior-pixel contract the press cache relies on; rewiring the input
 *   call sites across the Point types would change no fraction.
 * - [degenerateSpacingNeverSteps] pins the sample guard the equivalence
 *   relies on: only positive finite spacings reach the model.
 */
class MirrorFocalPortTest {
  private val pane = MirrorGeometry.Size(400.0, 800.0)
  private val picture = MirrorGeometry.Size(1440.0, 900.0)
  private val fitted = MirrorGeometry.fittedSize(pane, picture)
  private val fitBase = MirrorGeometry.fitScale(pane, picture)
  private val cover = MirrorGeometry.coverZoom(pane, picture)
  private val ceiling = MirrorGeometry.maxZoom(cover)
  private val mid = MirrorGeometry.Point(200.0, 400.0)

  private fun ctx(base: Double = fitBase): MirrorFocalZoom.Context =
    MirrorFocalZoom.Context(
      view = MirrorFocalZoom.Size(pane.width, pane.height),
      content = MirrorFocalZoom.Size(picture.width, picture.height),
      baseScale = base,
      maxScale = ceiling,
    )

  private fun stroke(
    startZoom: Double = MirrorGeometry.MIN_ZOOM,
    startPan: MirrorGeometry.Point = MirrorGeometry.Point.ZERO,
    spacing: Double = 100.0,
    at: MirrorGeometry.Point = mid,
  ) = MirrorPinchStroke(pane, picture, ceiling, startZoom, startPan, spacing, at)

  // MARK: - The per-sample entry is the reviewed step

  @Test
  fun stepIntoMatchesStepOnEveryInput() {
    val random = Random(20261214)
    val cursor = MirrorFocalZoom.Cursor()
    val degenerates = listOf(
      Double.NaN, Double.POSITIVE_INFINITY, Double.NEGATIVE_INFINITY,
      -2.0, -0.0, 0.0, 1e-320, 1e320,
    )
    repeat(2_000) { index ->
      val zoom = if (index % 7 == 0) degenerates[random.nextInt(degenerates.size)]
        else random.nextDouble(0.5, ceiling * 1.5)
      val (offX, offY) = if (index % 11 == 0) {
        degenerates[random.nextInt(degenerates.size)] to random.nextDouble(-500.0, 500.0)
      } else {
        random.nextDouble(-500.0, 500.0) to random.nextDouble(-500.0, 500.0)
      }
      val factor = if (index % 5 == 0) degenerates[random.nextInt(degenerates.size)]
        else random.nextDouble(0.2, 3.0)
      val focalX = random.nextDouble(-100.0, 500.0)
      val focalY = random.nextDouble(-100.0, 900.0)
      val panX = random.nextDouble(-60.0, 60.0)
      val panY = random.nextDouble(-60.0, 60.0)
      val state = MirrorFocalZoom.State(zoom, MirrorFocalZoom.Point(offX, offY))
      val c = ctx()
      val expected = MirrorFocalZoom.step(
        state,
        MirrorFocalZoom.Point(focalX, focalY),
        factor,
        MirrorFocalZoom.Point(panX, panY),
        c,
      )
      MirrorFocalZoom.stepInto(
        zoom, offX, offY, focalX, focalY, factor, panX, panY,
        pane.width, pane.height, picture.width, picture.height,
        fitBase, MirrorGeometry.MIN_ZOOM, ceiling, cursor,
      )
      assertEquals("zoom $index", expected.gestureZoom, cursor.gestureZoom, 0.0)
      assertEquals("offset x $index", expected.offset.x, cursor.offsetX, 0.0)
      assertEquals("offset y $index", expected.offset.y, cursor.offsetY, 0.0)
    }
  }

  // MARK: - The stroke the view owns

  @Test
  fun theStrokeUsesTheFocalModel() {
    val random = Random(1214)
    val c = ctx()
    val startZoom = 1.0 + random.nextDouble() * 4
    val limit = MirrorGeometry.panLimits(pane, fitted, startZoom)
    val startPan = MirrorGeometry.Point(
      (random.nextDouble() * 2 - 1) * limit.x,
      (random.nextDouble() * 2 - 1) * limit.y,
    )
    val stroke = stroke(startZoom, startPan)
    var state = MirrorFocalZoom.State(startZoom, MirrorFocalZoom.Point(startPan.x, startPan.y))
    var spacing = 100.0
    var lastSpacing = 100.0
    var at = mid
    repeat(300) { step ->
      spacing = (spacing * (1.0 + (random.nextDouble() - 0.5) * 0.2)).coerceIn(5.0, 2000.0)
      val next = MirrorGeometry.Point(
        (at.x + (random.nextDouble() - 0.5) * 50).coerceIn(0.0, pane.width),
        (at.y + (random.nextDouble() - 0.5) * 50).coerceIn(0.0, pane.height),
      )
      assertTrue(stroke.sample(spacing, next))
      state = MirrorFocalZoom.step(
        state,
        MirrorFocalZoom.Point(at.x, at.y),
        spacing / lastSpacing,
        MirrorFocalZoom.Point(next.x - at.x, next.y - at.y),
        c,
      )
      assertEquals("zoom $step", state.gestureZoom, stroke.zoom, 0.0)
      assertEquals("pan x $step", state.offset.x, stroke.panX, 0.0)
      assertEquals("pan y $step", state.offset.y, stroke.panY, 0.0)
      lastSpacing = spacing
      at = next
    }
  }

  @Test
  fun degenerateSpacingNeverSteps() {
    val stroke = stroke()
    assertTrue(stroke.sample(150.0, mid))
    val zoom = stroke.zoom
    val pan = stroke.pan
    for (bad in listOf(0.0, -40.0, Double.NaN, Double.POSITIVE_INFINITY, Double.NEGATIVE_INFINITY)) {
      assertFalse("spacing $bad must not step", stroke.sample(bad, MirrorGeometry.Point(10.0, 10.0)))
      assertEquals(zoom, stroke.zoom, 0.0)
      assertEquals(pan.x, stroke.panX, 0.0)
      assertEquals(pan.y, stroke.panY, 0.0)
    }
    // The rejected sample re-baselines nothing: the next valid sample still
    // measures from the last good fingers.
    assertTrue(stroke.sample(150.0, mid))
    assertEquals(zoom, stroke.zoom, 1e-12)
  }

  // MARK: - Focal invariance through the view's composition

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
  fun theFocalPointStaysUnderTheFingersThroughTheViewComposition() {
    val random = Random(20261214)
    var compared = 0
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
          // The view maps the touch through its own composition; the model
          // holds the picture point under the previous midpoint on the new one.
          val fraction = fractionUnder(from, beforeZoom, beforePan)
          val under = panePointOf(fraction, stroke.zoom, stroke.pan)
          assertEquals("step $step x", at.x, under.x, 1e-6)
          assertEquals("step $step y", at.y, under.y, 1e-6)
          compared += 1
        }
        beforeZoom = stroke.zoom
        beforePan = stroke.pan
        from = at
      }
    }
    assertTrue("most steps must compare unclamped, got $compared", compared >= 500)
  }

  // MARK: - Fit/fill is only the base scale

  @Test
  fun baseScaleChangesDoNotAlterGestureZoom() {
    val c = ctx()
    val fillBase = maxOf(pane.width / picture.width, pane.height / picture.height)
    val random = Random(77)
    repeat(200) {
      val kept = 1.0 + random.nextDouble() * (ceiling - 1.0)
      val state = MirrorFocalZoom.State(
        kept,
        MirrorFocalZoom.Point(random.nextDouble(-300.0, 300.0), random.nextDouble(-300.0, 300.0)),
      )
      // Fit -> fill: the logical gesture zoom is preserved exactly; only the
      // offset is re-derived against the new (roomier) limits.
      val moved = MirrorFocalZoom.withBaseScale(state, c, fillBase)
      assertEquals(kept, moved.gestureZoom, 0.0)
      val limits = MirrorFocalZoom.panLimits(c.view, c.content, fillBase, kept)
      assertTrue(abs(moved.offset.x) <= limits.x + 1e-12)
      assertTrue(abs(moved.offset.y) <= limits.y + 1e-12)
    }
    // The gesture never toggles the base: a stroke started at fill (cover)
    // scales in exact proportion to one started at fit, from the same fingers.
    val fitStroke = stroke(startZoom = MirrorGeometry.MIN_ZOOM)
    val fillStroke = stroke(startZoom = cover)
    var spacing = 100.0
    var unclamped = true
    repeat(10) {
      spacing *= 1.15
      assertTrue(fitStroke.sample(spacing, mid))
      assertTrue(fillStroke.sample(spacing, mid))
      unclamped = unclamped &&
        fitStroke.zoom in MirrorGeometry.MIN_ZOOM..ceiling &&
        fillStroke.zoom in MirrorGeometry.MIN_ZOOM..ceiling
      if (unclamped) {
        assertEquals(cover, fillStroke.zoom / fitStroke.zoom, 1e-9)
        assertEquals(0.0, fitStroke.panX, 0.0)
        assertEquals(0.0, fillStroke.panX, 0.0)
      }
    }
    assertTrue("the sequence must stay unclamped", unclamped)
  }

  // MARK: - Taps map through the same inverse

  @Test
  fun inverseMatchesFrameFraction() {
    val random = Random(4242)
    val c = ctx()
    val degenerates = listOf(
      Double.NaN, Double.POSITIVE_INFINITY, Double.NEGATIVE_INFINITY,
      -1e308, -3.0, 0.0, 1e308,
    )
    repeat(2_000) { index ->
      val zoom = if (index % 6 == 0) degenerates[random.nextInt(degenerates.size)]
        else random.nextDouble(0.2, ceiling * 1.2)
      val pan = MirrorGeometry.Point(
        if (index % 8 == 0) degenerates[random.nextInt(degenerates.size)] else random.nextDouble(-600.0, 600.0),
        if (index % 9 == 0) degenerates[random.nextInt(degenerates.size)] else random.nextDouble(-600.0, 600.0),
      )
      val at = MirrorGeometry.Point(random.nextDouble(-200.0, 600.0), random.nextDouble(-200.0, 1000.0))
      val state = MirrorFocalZoom.State(zoom, MirrorFocalZoom.Point(pan.x, pan.y))
      val expected = MirrorGeometry.frameFraction(at, pane, picture, zoom, pan)
      val actual = MirrorFocalZoom.inverse(MirrorFocalZoom.Point(at.x, at.y), state, c)
      if (expected == null) {
        assertTrue("inverse($at, $zoom, $pan) must be null", actual == null)
      } else {
        assertTrue("inverse($at, $zoom, $pan) must map", actual != null)
        assertEquals(expected.x, actual!!.x, 1e-12)
        assertEquals(expected.y, actual.y, 1e-12)
      }
    }
  }

  // MARK: - The stroke goes through the model

  private val mirrorPinch = "android/src/main/java/expo/modules/appsharemirror/MirrorPinch.kt"

  private fun moduleRoot(): File {
    System.getProperty("mirror.module.root")?.let { return File(it).absoluteFile }
    System.getenv("MIRROR_MODULE_ROOT")?.let { return File(it).absoluteFile }
    var dir: File? = File(System.getProperty("user.dir")).absoluteFile
    while (dir != null) {
      if (File(dir, mirrorPinch).isFile) return dir
      if (File(dir, "apps/mobile/modules/appshare-mirror/$mirrorPinch").isFile) {
        return File(dir, "apps/mobile/modules/appshare-mirror")
      }
      if (File(dir, "src/main/java/expo/modules/appsharemirror/MirrorPinch.kt").isFile) {
        return dir.parentFile
      }
      dir = dir.parentFile
    }
    throw AssertionError("appshare-mirror module not found from ${System.getProperty("user.dir")}")
  }

  @Test
  fun theStrokeStepsThroughTheFocalModel() {
    val pinch = File(moduleRoot(), mirrorPinch).readText()
    assertTrue(
      "MirrorPinchStroke must step through MirrorFocalZoom so the focal point " +
        "stays under the fingers",
      pinch.contains("MirrorFocalZoom.stepInto("),
    )
    assertFalse(
      "the old geometry step must be gone from the stroke; its formula now " +
        "lives in MirrorFocalZoom",
      pinch.contains("pinchStepInto"),
    )
  }
}
