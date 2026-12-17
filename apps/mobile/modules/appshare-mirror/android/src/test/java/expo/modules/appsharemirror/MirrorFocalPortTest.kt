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

  // MARK: - The focal point at the zoom clamp boundaries

  private fun focalCtx(
    base: Double = fitBase,
    floor: Double = MirrorGeometry.MIN_ZOOM,
  ): MirrorFocalZoom.Context = MirrorFocalZoom.Context(
    view = MirrorFocalZoom.Size(pane.width, pane.height),
    content = MirrorFocalZoom.Size(picture.width, picture.height),
    baseScale = base,
    maxScale = ceiling,
    minScale = floor,
  )

  /** Pan half-extents from the transform definition, not from the model. */
  private fun limitsAt(base: Double, zoom: Double): MirrorFocalZoom.Point =
    MirrorFocalZoom.Point(
      maxOf(0.0, (picture.width * base * zoom - pane.width) / 2.0),
      maxOf(0.0, (picture.height * base * zoom - pane.height) / 2.0),
    )

  private fun assertPanInside(state: MirrorFocalZoom.State, base: Double, label: String) {
    val limit = limitsAt(base, state.gestureZoom)
    assertTrue(
      "$label: pan x ${state.offset.x} outside ${limit.x}",
      abs(state.offset.x) <= limit.x + 1e-9,
    )
    assertTrue(
      "$label: pan y ${state.offset.y} outside ${limit.y}",
      abs(state.offset.y) <= limit.y + 1e-9,
    )
  }

  /**
   * The source point under [focal] before the step must land on
   * `focal + pan` after it: the model's anchor promise, checked through
   * [MirrorFocalZoom.inverse]/[MirrorFocalZoom.forward] (the view's fraction
   * composition) instead of repeating the step formula. Only for steps whose
   * pan is not clamped.
   */
  private fun assertAnchorHolds(
    before: MirrorFocalZoom.State,
    focal: MirrorFocalZoom.Point,
    factor: Double,
    pan: MirrorFocalZoom.Point,
    base: Double,
    floor: Double,
    label: String,
  ): MirrorFocalZoom.State {
    val c = focalCtx(base, floor)
    val after = MirrorFocalZoom.step(before, focal, factor, pan, c)
    assertPanInside(after, base, label)
    val fraction = MirrorFocalZoom.inverse(focal, before, c)!!
    val under = MirrorFocalZoom.forward(fraction, after, c)!!
    assertEquals("$label: anchor x", focal.x + pan.x, under.x, 1e-9)
    assertEquals("$label: anchor y", focal.y + pan.y, under.y, 1e-9)
    return after
  }

  private val bases = listOf(
    "Fit" to MirrorGeometry.MIN_ZOOM,
    "Fill" to MirrorGeometry.coverZoom(pane, picture),
  )

  @Test
  fun theFocalPointHoldsAtEveryZoomClampBoundary() {
    val focal = MirrorFocalZoom.Point(120.0, mid.y) // Off-centre x, centred y.
    for ((name, floor) in bases) {
      // At the floor, pulling further in holds the state (the effective ratio
      // is 1, not the requested one)...
      val atFloor = MirrorFocalZoom.State(floor, MirrorFocalZoom.Point(0.0, 0.0))
      val heldIn = assertAnchorHolds(
        atFloor, focal, 0.5, MirrorFocalZoom.Point(0.0, 0.0), fitBase, floor, "$name floor hold")
      assertEquals("$name floor holds", floor, heldIn.gestureZoom, 0.0)
      // ...while zooming in from the floor uses the full ratio: the boundary
      // is a start, not a dead zone.
      val outOfFloor = assertAnchorHolds(
        atFloor, focal, 1.5, MirrorFocalZoom.Point(0.0, 0.0), fitBase, floor, "$name floor out")
      assertEquals("$name floor out", floor * 1.5, outOfFloor.gestureZoom, 1e-12)
      // At the ceiling, spreading further holds...
      val atCeiling = MirrorFocalZoom.State(ceiling, MirrorFocalZoom.Point(0.0, 0.0))
      val heldOut = assertAnchorHolds(
        atCeiling, focal, 2.0, MirrorFocalZoom.Point(0.0, 0.0), fitBase, floor, "$name ceiling hold")
      assertEquals("$name ceiling holds", ceiling, heldOut.gestureZoom, 0.0)
      // ...and pulling back leaves with the full ratio.
      val intoCeiling = assertAnchorHolds(
        atCeiling, focal, 0.5, MirrorFocalZoom.Point(0.0, 0.0), fitBase, floor, "$name ceiling in")
      assertEquals("$name ceiling in", ceiling * 0.5, intoCeiling.gestureZoom, 1e-12)
      // Landing exactly on each boundary: the ratio is the full one, so the
      // anchor still holds on the exact boundary state.
      val onCeiling = assertAnchorHolds(
        MirrorFocalZoom.State(ceiling / 2, MirrorFocalZoom.Point(0.0, 0.0)),
        focal, 2.0, MirrorFocalZoom.Point(0.0, 0.0), fitBase, floor, "$name land ceiling")
      assertEquals("$name lands on the ceiling", ceiling, onCeiling.gestureZoom, 0.0)
      // At the floor the limits can be zero on both axes, so the exact landing
      // is checked from the centre, where the anchor can hold at all.
      val centre = MirrorFocalZoom.Point(pane.width / 2, pane.height / 2)
      val onFloor = assertAnchorHolds(
        MirrorFocalZoom.State(floor * 4, MirrorFocalZoom.Point(0.0, 0.0)),
        centre, 0.25, MirrorFocalZoom.Point(0.0, 0.0), fitBase, floor, "$name land floor")
      assertEquals("$name lands on the floor", floor, onFloor.gestureZoom, 1e-12)
    }
  }

  // MARK: - Pan clamps at every edge

  @Test
  fun thePanClampsAtEveryEdgeForFitAndFillBases() {
    val centre = MirrorFocalZoom.Point(pane.width / 2, pane.height / 2)
    for ((name, floor) in bases) {
      val c = focalCtx(floor = floor)
      val zoom = maxOf(floor * 4.0, 4.0)
      val limit = limitsAt(fitBase, zoom)
      assertTrue("$name: the fixture must overflow the view", limit.x > 1.0 && limit.y > 1.0)
      val inside = MirrorFocalZoom.State(
        zoom, MirrorFocalZoom.Point(-limit.x / 2, -limit.y / 2))
      val edges = listOf(
        Triple("right", MirrorFocalZoom.Point(limit.x * 2 + 1_000, 0.0),
          MirrorFocalZoom.Point(limit.x, -limit.y / 2)),
        Triple("left", MirrorFocalZoom.Point(-limit.x * 2 - 1_000, 0.0),
          MirrorFocalZoom.Point(-limit.x, -limit.y / 2)),
        Triple("bottom", MirrorFocalZoom.Point(0.0, limit.y * 2 + 1_000),
          MirrorFocalZoom.Point(-limit.x / 2, limit.y)),
        Triple("top", MirrorFocalZoom.Point(0.0, -limit.y * 2 - 1_000),
          MirrorFocalZoom.Point(-limit.x / 2, -limit.y)),
      )
      for ((edge, pan, expected) in edges) {
        val after = MirrorFocalZoom.step(inside, centre, 1.0, pan, c)
        assertEquals("$name $edge x", expected.x, after.offset.x, 1e-12)
        assertEquals("$name $edge y", expected.y, after.offset.y, 1e-12)
        // Already at the edge, one more push the same way changes nothing.
        val held = MirrorFocalZoom.step(after, centre, 1.0, pan, c)
        assertEquals("$name $edge held x", after.offset.x, held.offset.x, 0.0)
        assertEquals("$name $edge held y", after.offset.y, held.offset.y, 0.0)
      }
      // A pan exactly at the limit is already legal: it is not shaved.
      val exact = MirrorFocalZoom.step(
        MirrorFocalZoom.State(zoom, MirrorFocalZoom.Point(0.0, 0.0)), centre, 1.0, limit, c)
      assertEquals("$name exact x", limit.x, exact.offset.x, 1e-12)
      assertEquals("$name exact y", limit.y, exact.offset.y, 1e-12)
    }
  }

  // MARK: - Scale bounds: the base floor, five covers

  @Test
  fun theScaleFloorIsTheBaseAndTheCeilingIsFiveCovers() {
    assertEquals("the ceiling is five covers", 5.0, MirrorGeometry.MAGNIFY, 0.0)
    assertEquals(cover * MirrorGeometry.MAGNIFY, ceiling, 0.0)
    val centre = MirrorFocalZoom.Point(pane.width / 2, pane.height / 2)
    for ((name, floor) in bases) {
      val c = focalCtx(floor = floor)
      // The floor is the base, exactly: even a vanishing factor cannot pass it.
      var after = MirrorFocalZoom.step(
        MirrorFocalZoom.State(floor * 3, MirrorFocalZoom.Point(0.0, 0.0)),
        centre, 1e-9, MirrorFocalZoom.Point(0.0, 0.0), c)
      assertEquals("$name floor", floor, after.gestureZoom, 0.0)
      // The ceiling is exactly five covers, however hard the spread.
      after = MirrorFocalZoom.step(
        MirrorFocalZoom.State(floor, MirrorFocalZoom.Point(0.0, 0.0)),
        centre, 1e9, MirrorFocalZoom.Point(0.0, 0.0), c)
      assertEquals("$name ceiling", ceiling, after.gestureZoom, 0.0)
      // Out-of-range starts sanitize onto the same bounds.
      after = MirrorFocalZoom.step(
        MirrorFocalZoom.State(ceiling * 2, MirrorFocalZoom.Point(0.0, 0.0)),
        centre, 1.0, MirrorFocalZoom.Point(0.0, 0.0), c)
      assertEquals("$name above the ceiling", ceiling, after.gestureZoom, 0.0)
      after = MirrorFocalZoom.step(
        MirrorFocalZoom.State(0.25, MirrorFocalZoom.Point(0.0, 0.0)),
        centre, 1.0, MirrorFocalZoom.Point(0.0, 0.0), c)
      assertEquals("$name below the floor", floor, after.gestureZoom, 0.0)
      // clampScale is the single authority for the bounds.
      assertEquals(floor, MirrorFocalZoom.clampScale(Double.NaN, floor, ceiling), 0.0)
      assertEquals(floor, MirrorFocalZoom.clampScale(floor / 2, floor, ceiling), 0.0)
      assertEquals(ceiling, MirrorFocalZoom.clampScale(ceiling * 2, floor, ceiling), 0.0)
      assertEquals(floor * 2, MirrorFocalZoom.clampScale(floor * 2, floor, ceiling), 0.0)
    }
  }

  // MARK: - Reversal at each limit

  @Test
  fun reversingAtEachLimitLeavesAtOnce() {
    val centre = MirrorFocalZoom.Point(pane.width / 2, pane.height / 2)
    for ((name, floor) in bases) {
      val c = focalCtx(floor = floor)
      // The ceiling: one more spread holds, the first pull-back leaves at once.
      var state = MirrorFocalZoom.step(
        MirrorFocalZoom.State(ceiling / 2, MirrorFocalZoom.Point(0.0, 0.0)), centre, 2.0,
        MirrorFocalZoom.Point(0.0, 0.0), c)
      assertEquals("$name reaches the ceiling", ceiling, state.gestureZoom, 0.0)
      var pushed = MirrorFocalZoom.step(
        state, centre, 1.5, MirrorFocalZoom.Point(0.0, 0.0), c)
      assertEquals("$name ceiling holds", ceiling, pushed.gestureZoom, 0.0)
      var reversed = MirrorFocalZoom.step(
        pushed, centre, 0.9, MirrorFocalZoom.Point(0.0, 0.0), c)
      assertTrue("$name ceiling reversal must move at once", reversed.gestureZoom < ceiling)
      assertEquals("$name ceiling reversal", ceiling * 0.9, reversed.gestureZoom, 1e-12)
      // The floor: the same in the other direction.
      state = MirrorFocalZoom.step(
        MirrorFocalZoom.State(floor * 4, MirrorFocalZoom.Point(0.0, 0.0)), centre, 0.25,
        MirrorFocalZoom.Point(0.0, 0.0), c)
      assertEquals("$name reaches the floor", floor, state.gestureZoom, 1e-12)
      pushed = MirrorFocalZoom.step(state, centre, 0.5, MirrorFocalZoom.Point(0.0, 0.0), c)
      assertEquals("$name floor holds", floor, pushed.gestureZoom, 0.0)
      reversed = MirrorFocalZoom.step(pushed, centre, 1.1, MirrorFocalZoom.Point(0.0, 0.0), c)
      assertTrue("$name floor reversal must move at once", reversed.gestureZoom > floor)
      assertEquals("$name floor reversal", floor * 1.1, reversed.gestureZoom, 1e-12)
      // The clamp drops the excess instead of banking it: reversing after a
      // clamped push leaves from the boundary, it is not a no-op.
      val overshot = MirrorFocalZoom.step(
        MirrorFocalZoom.State(ceiling / 2, MirrorFocalZoom.Point(0.0, 0.0)), centre, 4.0,
        MirrorFocalZoom.Point(0.0, 0.0), c)
      assertEquals(ceiling, overshot.gestureZoom, 0.0)
      val back = MirrorFocalZoom.step(
        overshot, centre, 0.5, MirrorFocalZoom.Point(0.0, 0.0), c)
      assertEquals(ceiling * 0.5, back.gestureZoom, 1e-12)
      // Each pan edge: pushing holds the edge, the first pull toward the
      // centre moves off it.
      val zoom = maxOf(floor * 4.0, 4.0)
      val limit = limitsAt(fitBase, zoom)
      val corners = listOf(
        MirrorFocalZoom.Point(limit.x, limit.y) to MirrorFocalZoom.Point(-10.0, -20.0),
        MirrorFocalZoom.Point(-limit.x, -limit.y) to MirrorFocalZoom.Point(10.0, 20.0),
      )
      for ((atEdge, pull) in corners) {
        val edgeState = MirrorFocalZoom.State(zoom, atEdge)
        val still = MirrorFocalZoom.step(
          edgeState, centre, 1.0, MirrorFocalZoom.Point(atEdge.x * 10, atEdge.y * 10), c)
        assertEquals("$name edge held x", atEdge.x, still.offset.x, 1e-12)
        assertEquals("$name edge held y", atEdge.y, still.offset.y, 1e-12)
        val off = MirrorFocalZoom.step(still, centre, 1.0, pull, c)
        assertEquals("$name edge leaves x", atEdge.x + pull.x, off.offset.x, 1e-9)
        assertEquals("$name edge leaves y", atEdge.y + pull.y, off.offset.y, 1e-9)
      }
    }
  }

  // MARK: - Composition equals one step

  private fun isInterior(
    state: MirrorFocalZoom.State,
    base: Double,
    floor: Double,
  ): Boolean {
    val limit = limitsAt(base, state.gestureZoom)
    return state.gestureZoom > floor + 1e-9 && state.gestureZoom < ceiling - 1e-9 &&
      abs(state.offset.x) <= limit.x - 1e-9 && abs(state.offset.y) <= limit.y - 1e-9
  }

  @Test
  fun unclampedStepsComposeToTheSameStateAsOneStep() {
    val random = Random(20261215)
    for ((name, floor) in bases) {
      val c = focalCtx(floor = floor)
      repeat(300) { index ->
        // Start far above the floor and keep the factors near 1, so every
        // step of the fixture is interior and composition is exact math.
        val state = MirrorFocalZoom.State(
          8.0,
          MirrorFocalZoom.Point(random.nextDouble(-100.0, 100.0), random.nextDouble(-100.0, 100.0)),
        )
        val f0 = MirrorFocalZoom.Point(
          random.nextDouble(0.0, pane.width), random.nextDouble(0.0, pane.height))
        val k1 = 0.9 + random.nextDouble() * 0.2
        val p1 = MirrorFocalZoom.Point(
          random.nextDouble(-20.0, 20.0), random.nextDouble(-20.0, 20.0))
        val k2 = 0.9 + random.nextDouble() * 0.2
        val p2 = MirrorFocalZoom.Point(
          random.nextDouble(-20.0, 20.0), random.nextDouble(-20.0, 20.0))
        // The second step's focal is the first one's landing point: the
        // fingers are tracked, not the picture.
        val f1 = MirrorFocalZoom.Point(f0.x + p1.x, f0.y + p1.y)
        val s1 = MirrorFocalZoom.step(state, f0, k1, p1, c)
        val s2 = MirrorFocalZoom.step(s1, f1, k2, p2, c)
        val one = MirrorFocalZoom.step(
          state, f0, k1 * k2, MirrorFocalZoom.Point(p1.x + p2.x, p1.y + p2.y), c)
        assertTrue(
          "$name $index: the fixture must stay unclamped",
          isInterior(s1, fitBase, floor) && isInterior(s2, fitBase, floor) &&
            isInterior(one, fitBase, floor),
        )
        assertEquals("$name $index zoom", one.gestureZoom, s2.gestureZoom, 1e-12)
        assertEquals("$name $index pan x", one.offset.x, s2.offset.x, 1e-9)
        assertEquals("$name $index pan y", one.offset.y, s2.offset.y, 1e-9)
        // And the anchor tracks through both: the fraction under the first
        // focal ends under the fingers' final midpoint.
        val fraction = MirrorFocalZoom.inverse(f0, state, c)!!
        val under = MirrorFocalZoom.forward(fraction, s2, c)!!
        assertEquals("$name $index anchor x", f0.x + p1.x + p2.x, under.x, 1e-9)
        assertEquals("$name $index anchor y", f0.y + p1.y + p2.y, under.y, 1e-9)
      }
    }
  }

  // MARK: - Degenerate inputs

  @Test
  fun degenerateZoomAndFactorInputsSanitizeToTheFloor() {
    val centre = MirrorFocalZoom.Point(pane.width / 2, pane.height / 2)
    val degenerates = listOf(
      Double.NaN, Double.POSITIVE_INFINITY, Double.NEGATIVE_INFINITY,
      0.0, -0.0, -3.0, 1e-320,
    )
    for ((name, floor) in bases) {
      val c = focalCtx(floor = floor)
      for (bad in degenerates) {
        // A non-positive or non-finite start zoom reads as the floor.
        val fromBadZoom = MirrorFocalZoom.step(
          MirrorFocalZoom.State(bad, MirrorFocalZoom.Point(0.0, 0.0)),
          centre, 1.0, MirrorFocalZoom.Point(0.0, 0.0), c)
        assertEquals("$name zoom $bad", floor, fromBadZoom.gestureZoom, 0.0)
        assertEquals("$name zoom $bad centres x", 0.0, fromBadZoom.offset.x, 0.0)
        assertEquals("$name zoom $bad centres y", 0.0, fromBadZoom.offset.y, 0.0)
      }
      // A non-positive or non-finite factor keeps the zoom (the pan still applies)...
      for (bad in listOf(
        Double.NaN, Double.POSITIVE_INFINITY, Double.NEGATIVE_INFINITY, 0.0, -0.0, -3.0)) {
        val fromBadFactor = MirrorFocalZoom.step(
          MirrorFocalZoom.State(floor * 2, MirrorFocalZoom.Point(0.0, 0.0)),
          centre, bad, MirrorFocalZoom.Point(0.0, 0.0), c)
        assertEquals("$name factor $bad", floor * 2, fromBadFactor.gestureZoom, 1e-12)
      }
      // ...while a tiny positive factor is a real factor: it shrinks to the floor.
      val tiny = MirrorFocalZoom.step(
        MirrorFocalZoom.State(floor * 2, MirrorFocalZoom.Point(0.0, 0.0)),
        centre, 1e-320, MirrorFocalZoom.Point(0.0, 0.0), c)
      assertEquals("$name tiny factor", floor, tiny.gestureZoom, 0.0)
    }
  }

  @Test
  fun degenerateGeometryCentresThePictureAndRefusesTheInverse() {
    val view = MirrorFocalZoom.Size(pane.width, pane.height)
    val content = MirrorFocalZoom.Size(picture.width, picture.height)
    val centre = MirrorFocalZoom.Point(pane.width / 2, pane.height / 2)
    val state = MirrorFocalZoom.State(2.0, MirrorFocalZoom.Point(0.0, 0.0))
    // A non-finite view has no pan room: the limits are zero, and the step
    // still reports a valid zoom.
    for (bad in listOf(Double.NaN, Double.POSITIVE_INFINITY)) {
      val c = MirrorFocalZoom.Context(
        MirrorFocalZoom.Size(bad, pane.height), content, fitBase, ceiling)
      val limit = MirrorFocalZoom.panLimits(c.view, c.content, c.baseScale, 2.0)
      assertEquals("view $bad limits x", 0.0, limit.x, 0.0)
      assertEquals("view $bad limits y", 0.0, limit.y, 0.0)
      val after = MirrorFocalZoom.step(
        state, centre, 1.5, MirrorFocalZoom.Point(0.0, 0.0), c)
      assertEquals("view $bad zoom", 3.0, after.gestureZoom, 0.0)
    }
    // A degenerate content or base draws nothing: zero limits and no
    // inverse/forward fraction, rather than a made-up one.
    for (bad in listOf(0.0, -1.0, Double.NaN, Double.POSITIVE_INFINITY)) {
      val contexts = listOf(
        MirrorFocalZoom.Context(view, MirrorFocalZoom.Size(bad, picture.height), fitBase, ceiling),
        MirrorFocalZoom.Context(view, content, bad, ceiling),
      )
      for (c in contexts) {
        val limit = MirrorFocalZoom.panLimits(c.view, c.content, c.baseScale, 2.0)
        assertEquals("content/base $bad limits x", 0.0, limit.x, 0.0)
        assertEquals("content/base $bad limits y", 0.0, limit.y, 0.0)
        assertTrue("content/base $bad inverse", MirrorFocalZoom.inverse(centre, state, c) == null)
        assertTrue(
          "content/base $bad forward",
          MirrorFocalZoom.forward(MirrorFocalZoom.Point(0.5, 0.5), state, c) == null)
        val after = MirrorFocalZoom.step(
          state, centre, 1.5, MirrorFocalZoom.Point(0.0, 0.0), c)
        assertEquals("content/base $bad centres x", 0.0, after.offset.x, 0.0)
        assertEquals("content/base $bad centres y", 0.0, after.offset.y, 0.0)
      }
    }
  }

  @Test
  fun nonFiniteAnchorInputsKeepTheZoomValidAndThePanInside() {
    val c = ctx()
    val bad = listOf(Double.NaN, Double.POSITIVE_INFINITY, Double.NEGATIVE_INFINITY)
    for (value in bad) {
      for (factor in listOf(0.5, 1.0, 2.0)) {
        // A non-finite focal, pan or start offset can poison the offset; it
        // never poisons the zoom or the range, because the zoom is sanitized
        // before the anchor math runs.
        val outs = listOf(
          MirrorFocalZoom.step(
            MirrorFocalZoom.State(2.0, MirrorFocalZoom.Point(0.0, 0.0)),
            MirrorFocalZoom.Point(value, 400.0), factor, MirrorFocalZoom.Point(0.0, 0.0), c),
          MirrorFocalZoom.step(
            MirrorFocalZoom.State(2.0, MirrorFocalZoom.Point(0.0, 0.0)),
            MirrorFocalZoom.Point(200.0, 400.0), factor, MirrorFocalZoom.Point(value, 0.0), c),
          MirrorFocalZoom.step(
            MirrorFocalZoom.State(2.0, MirrorFocalZoom.Point(value, 0.0)),
            MirrorFocalZoom.Point(200.0, 400.0), factor, MirrorFocalZoom.Point(0.0, 0.0), c),
        )
        for (after in outs) {
          assertTrue("$value: zoom must stay finite", after.gestureZoom.isFinite())
          assertTrue(
            "$value: zoom must stay in range",
            after.gestureZoom >= MirrorGeometry.MIN_ZOOM && after.gestureZoom <= ceiling)
          // A poisoned anchor sanitizes to the centre: a non-finite focal,
          // pan or start offset is never laundered into a valid-looking pan,
          // and never leaks as a non-finite one either.
          val limit = limitsAt(fitBase, after.gestureZoom)
          assertEquals("$value: poisoned pan x must centre", 0.0, after.offset.x, 0.0)
          assertEquals("$value: poisoned pan y must centre", 0.0, after.offset.y, 0.0)
          assertTrue(abs(after.offset.x) <= limit.x + 1e-9)
          assertTrue(abs(after.offset.y) <= limit.y + 1e-9)
        }
      }
    }
    // Finite anchor inputs from a degenerate start still land inside.
    for (zoom in bad + listOf(0.0, -2.0)) {
      for (offset in listOf(
        MirrorFocalZoom.Point(0.0, 0.0), MirrorFocalZoom.Point(-1e300, 1e300))) {
        val after = MirrorFocalZoom.step(
          MirrorFocalZoom.State(zoom, offset), MirrorFocalZoom.Point(200.0, 400.0), 1.0,
          MirrorFocalZoom.Point(0.0, 0.0), c)
        assertEquals("$zoom $offset zoom", MirrorGeometry.MIN_ZOOM, after.gestureZoom, 0.0)
        val limit = limitsAt(fitBase, after.gestureZoom)
        assertTrue("$zoom $offset x", abs(after.offset.x) <= limit.x + 1e-9)
        assertTrue("$zoom $offset y", abs(after.offset.y) <= limit.y + 1e-9)
      }
    }
  }

  // MARK: - A fold holds the kept drawing to the new range

  /**
   * A Galaxy Fold cover<->inner switch re-derives the drawing against the new
   * pane: unfolding lowers the ceiling, folding back raises the Fill floor, and
   * the pan re-clamps at the held zoom. Nothing may leave the drawing.
   */
  @Test
  fun aFoldHoldsTheKeptZoomToTheNewRange() {
    val folded = MirrorGeometry.Size(360.0, 840.0)
    val unfolded = MirrorGeometry.Size(712.0, 844.0)
    val fillBase = MirrorGeometry.fitScale(unfolded, picture)
    fun context(view: MirrorGeometry.Size) = MirrorFocalZoom.Context(
      view = MirrorFocalZoom.Size(view.width, view.height),
      content = MirrorFocalZoom.Size(picture.width, picture.height),
      baseScale = fillBase,
      maxScale = MirrorGeometry.maxZoom(MirrorGeometry.coverZoom(view, picture)),
      minScale = MirrorGeometry.coverZoom(view, picture),
    )

    // Unfolding lowers the ceiling: the cover-sized zoom follows it down.
    val wide = context(unfolded)
    val overCeiling = MirrorGeometry.maxZoom(MirrorGeometry.coverZoom(folded, picture))
    assertTrue(overCeiling > wide.maxScale)
    val held = MirrorFocalZoom.withViewSize(
      MirrorFocalZoom.State(overCeiling, MirrorFocalZoom.Point(0.0, 0.0)), wide, wide.view,
    )
    assertEquals(wide.maxScale, held.gestureZoom, 1e-9)

    // Folding back raises the Fill floor: a kept zoom under the cover is lifted.
    val narrow = context(folded)
    assertTrue(narrow.minScale > MirrorGeometry.MIN_ZOOM)
    val lifted = MirrorFocalZoom.withViewSize(
      MirrorFocalZoom.State(MirrorGeometry.MIN_ZOOM, MirrorFocalZoom.Point(0.0, 0.0)),
      narrow, narrow.view,
    )
    assertEquals(narrow.minScale, lifted.gestureZoom, 1e-9)

    // A zoom inside the range is kept as is, never snapped to 1.
    val inside = MirrorFocalZoom.withViewSize(
      MirrorFocalZoom.State(6.0, MirrorFocalZoom.Point(0.0, 0.0)), narrow, narrow.view,
    )
    assertEquals(6.0, inside.gestureZoom, 0.0)

    // The pan is re-clamped to the smaller view at the held zoom.
    val panned = MirrorFocalZoom.withViewSize(
      MirrorFocalZoom.State(6.0, MirrorFocalZoom.Point(1e6, 1e6)), narrow, narrow.view,
    )
    val limit = MirrorGeometry.panLimits(
      MirrorGeometry.Size(narrow.view.width, narrow.view.height),
      MirrorGeometry.Size(picture.width * fillBase, picture.height * fillBase),
      panned.gestureZoom,
    )
    assertEquals(limit.x, panned.offset.x, 1e-9)
    assertEquals(limit.y, panned.offset.y, 1e-9)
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
