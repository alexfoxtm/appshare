import Foundation

// Offline probe for the focal-zoom arithmetic on the Swift side. It opens no
// socket, starts no shell and touches no user data:
//   swiftc apps/mobile/modules/appshare-mirror/ios/MirrorGeometry.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorPinch.swift \
//     apps/mobile/modules/appshare-mirror/tests/MirrorFocalProbe.swift \
//     -o /tmp/MirrorFocalProbe && /tmp/MirrorFocalProbe
//
// iOS has no MirrorFocalZoom port: MirrorGeometry.pinchStep is the focal step
// (from -> to, anchored, clamped) and MirrorPinchStroke freezes the Fit/Fill
// base on top. This probe pins the same invariants MirrorFocalPortTest pins
// for MirrorFocalZoom on Android:
//
// - the point under `from` lands on `to` at every zoom clamp boundary;
// - the pan clamps at each of the four edges and holds there;
// - the zoom floor is 1 (the Fill stroke floors at the cover) and the
//   ceiling is five covers;
// - the first step back from a limit leaves at once (no dead zone);
// - degenerate zoom/factor/anchor inputs sanitize, degenerate drawings refuse
//   a fraction;
// - unclamped steps compose to one step from the baseline.

@main
private struct MirrorFocalProbe {
  private static let pane = MirrorGeometry.Size(width: 400, height: 800)
  private static let picture = MirrorGeometry.Size(width: 1440, height: 900)
  private static let fitted = MirrorGeometry.fittedSize(pane: pane, picture: picture)
  private static let cover = MirrorGeometry.coverZoom(pane: pane, picture: picture)
  private static let ceiling = MirrorGeometry.maxZoom(coverZoom: cover)
  private static let centre = MirrorGeometry.Point(x: pane.width / 2, y: pane.height / 2)

  static func main() {
    theAnchorHoldsAtEveryZoomClampBoundary()
    thePanClampsAtEveryEdge()
    theScaleFloorIsOneAndTheCeilingIsFiveCovers()
    aFillStrokeFloorsAtTheCoverAndHoldsItsCeiling()
    reversingAtEachLimitLeavesAtOnce()
    degenerateInputsSanitize()
    unclampedStepsComposeToTheSameStateAsOneStep()
    print(
      "PASS mirror focal: anchor at every boundary, four pan edges, base floor "
        + "and five-cover ceiling, reversal, degenerate, composition")
  }

  // MARK: - Expectations

  private static func expect(_ condition: Bool, _ message: @autoclosure () -> String) {
    precondition(condition, message())
  }

  private static func expectClose(
    _ actual: Double, _ expected: Double, _ tolerance: Double, _ label: @autoclosure () -> String
  ) {
    precondition(
      abs(actual - expected) <= tolerance,
      "\(label()): expected \(expected), got \(actual)")
  }

  // MARK: - Helpers

  /// Pan half-extents from the transform definition, not from the model.
  private static func limits(_ zoom: Double) -> MirrorGeometry.Point {
    MirrorGeometry.Point(
      x: max(0.0, (fitted.width * zoom - pane.width) / 2),
      y: max(0.0, (fitted.height * zoom - pane.height) / 2))
  }

  private static func step(
    zoom: Double, pan: MirrorGeometry.Point,
    from: MirrorGeometry.Point, to: MirrorGeometry.Point,
    factor: Double, maxZoom: Double = ceiling
  ) -> (zoom: Double, pan: MirrorGeometry.Point) {
    MirrorGeometry.pinchStep(
      zoom: zoom, pan: pan, pane: pane, fitted: fitted, maxZoom: maxZoom,
      from: from, to: to, factor: factor)
  }

  private static func panePointOf(
    fraction: MirrorGeometry.Point, zoom: Double, pan: MirrorGeometry.Point
  ) -> MirrorGeometry.Point {
    let drawnWidth = fitted.width * zoom
    let drawnHeight = fitted.height * zoom
    let left = pane.width / 2 - drawnWidth / 2 + pan.x
    let top = pane.height / 2 - drawnHeight / 2 + pan.y
    return MirrorGeometry.Point(
      x: left + fraction.x * drawnWidth, y: top + fraction.y * drawnHeight)
  }

  /// The anchor promise through the view's own fraction composition, only
  /// for steps whose pan is not clamped.
  private static func expectAnchorHolds(
    before: (zoom: Double, pan: MirrorGeometry.Point),
    from: MirrorGeometry.Point, to: MirrorGeometry.Point, factor: Double,
    _ label: String
  ) -> (zoom: Double, pan: MirrorGeometry.Point) {
    let after = step(
      zoom: before.zoom, pan: before.pan, from: from, to: to, factor: factor)
    let limit = limits(after.zoom)
    expect(abs(after.pan.x) <= limit.x + 1e-9, "\(label): pan x outside its limit")
    expect(abs(after.pan.y) <= limit.y + 1e-9, "\(label): pan y outside its limit")
    guard
      let fraction = MirrorGeometry.frameFraction(
        point: from, pane: pane, picture: picture, zoom: before.zoom, pan: before.pan)
    else { preconditionFailure("\(label): no fraction") }
    let under = panePointOf(fraction: fraction, zoom: after.zoom, pan: after.pan)
    expectClose(under.x, to.x, 1e-9, "\(label): anchor x")
    expectClose(under.y, to.y, 1e-9, "\(label): anchor y")
    return after
  }

  // MARK: - Focal invariance at every zoom clamp boundary

  private static func theAnchorHoldsAtEveryZoomClampBoundary() {
    let from = MirrorGeometry.Point(x: 120, y: centre.y) // Off-centre x, centred y.
    // At the floor, pulling further in holds the state (the effective ratio
    // is 1, not the requested one)...
    var after = expectAnchorHolds(
      before: (1.0, .zero), from: from, to: from, factor: 0.5, "floor hold")
    expectClose(after.zoom, 1.0, 0, "the floor holds")
    // ...while zooming in from the floor uses the full ratio.
    after = expectAnchorHolds(
      before: (1.0, .zero), from: from, to: from, factor: 1.5, "floor out")
    expectClose(after.zoom, 1.5, 1e-12, "the floor is a start, not a dead zone")
    // At the ceiling, spreading further holds...
    after = expectAnchorHolds(
      before: (ceiling, .zero), from: from, to: from, factor: 2.0, "ceiling hold")
    expectClose(after.zoom, ceiling, 1e-12, "the ceiling holds")
    // ...and pulling back leaves with the full ratio.
    after = expectAnchorHolds(
      before: (ceiling, .zero), from: from, to: from, factor: 0.5, "ceiling in")
    expectClose(after.zoom, ceiling / 2, 1e-12, "the ceiling reversal uses the full ratio")
    // Landing exactly on each boundary: the ratio is the full one, so the
    // anchor still holds on the exact boundary state.
    after = expectAnchorHolds(
      before: (ceiling / 2, .zero), from: from, to: from, factor: 2.0, "land ceiling")
    expectClose(after.zoom, ceiling, 1e-12, "lands on the ceiling")
    // At the floor the limits can be zero on both axes, so the exact landing
    // is checked from the centre, where the anchor can hold at all.
    after = expectAnchorHolds(
      before: (4.0, .zero), from: centre, to: centre, factor: 0.25, "land floor")
    expectClose(after.zoom, 1.0, 1e-12, "lands on the floor")
  }

  // MARK: - Pan clamps at every edge

  private static func thePanClampsAtEveryEdge() {
    let zoom = 4.0
    let limit = limits(zoom)
    expect(limit.x > 1 && limit.y > 1, "the fixture must overflow the view")
    let inside = MirrorGeometry.Point(x: -limit.x / 2, y: -limit.y / 2)
    let edges: [(String, MirrorGeometry.Point, MirrorGeometry.Point)] = [
      ("right", MirrorGeometry.Point(x: limit.x * 2 + 1_000, y: 0),
        MirrorGeometry.Point(x: limit.x, y: -limit.y / 2)),
      ("left", MirrorGeometry.Point(x: -limit.x * 2 - 1_000, y: 0),
        MirrorGeometry.Point(x: -limit.x, y: -limit.y / 2)),
      ("bottom", MirrorGeometry.Point(x: 0, y: limit.y * 2 + 1_000),
        MirrorGeometry.Point(x: -limit.x / 2, y: limit.y)),
      ("top", MirrorGeometry.Point(x: 0, y: -limit.y * 2 - 1_000),
        MirrorGeometry.Point(x: -limit.x / 2, y: -limit.y)),
    ]
    for (edge, pan, expected) in edges {
      // pinchStep takes `to`, not a pan delta: to = from + pan.
      let to = MirrorGeometry.Point(x: centre.x + pan.x, y: centre.y + pan.y)
      let after = step(zoom: zoom, pan: inside, from: centre, to: to, factor: 1.0)
      expectClose(after.pan.x, expected.x, 1e-12, "\(edge) x")
      expectClose(after.pan.y, expected.y, 1e-12, "\(edge) y")
      // Already at the edge, one more push the same way changes nothing.
      let held = step(zoom: after.zoom, pan: after.pan, from: centre, to: to, factor: 1.0)
      expectClose(held.pan.x, after.pan.x, 0, "\(edge) held x")
      expectClose(held.pan.y, after.pan.y, 0, "\(edge) held y")
    }
    // A pan exactly at the limit is already legal: it is not shaved.
    let exact = step(
      zoom: zoom, pan: .zero, from: centre,
      to: MirrorGeometry.Point(x: centre.x + limit.x, y: centre.y + limit.y), factor: 1.0)
    expectClose(exact.pan.x, limit.x, 1e-12, "exact x")
    expectClose(exact.pan.y, limit.y, 1e-12, "exact y")
  }

  // MARK: - Scale bounds

  private static func theScaleFloorIsOneAndTheCeilingIsFiveCovers() {
    expectClose(MirrorGeometry.magnify, 5.0, 0, "the ceiling is five covers")
    expectClose(ceiling, cover * 5.0, 0, "ceiling = 5 * cover")
    // The step's floor is always 1; a Fill stroke floors at the cover on top.
    var after = step(zoom: 3.0, pan: .zero, from: centre, to: centre, factor: 1e-9)
    expectClose(after.zoom, 1.0, 0, "the floor is exact")
    after = step(zoom: 1.0, pan: .zero, from: centre, to: centre, factor: 1e9)
    expectClose(after.zoom, ceiling, 0, "the ceiling is exact")
    after = step(zoom: ceiling * 2, pan: .zero, from: centre, to: centre, factor: 1.0)
    expectClose(after.zoom, ceiling, 0, "above the ceiling sanitizes")
    after = step(zoom: 0.25, pan: .zero, from: centre, to: centre, factor: 1.0)
    expectClose(after.zoom, 1.0, 0, "below the floor sanitizes")
    expectClose(MirrorGeometry.clampZoom(.nan, maxZoom: ceiling), 1.0, 0, "NaN reads as the floor")
    expectClose(
      MirrorGeometry.clampZoom(ceiling * 2, maxZoom: ceiling), ceiling, 0,
      "clampZoom holds the ceiling")
  }

  private static func aFillStrokeFloorsAtTheCoverAndHoldsItsCeiling() {
    let stroke = MirrorPinchStroke(
      pane: pane, picture: picture, ceiling: ceiling, startZoom: cover, startPan: .zero,
      spacing: 100, mid: centre, base: .fill)
    expectClose(stroke.floor, cover, 0, "the Fill floor is the cover")
    // Pull in hard: the floor holds exactly and the stroke never reports fit.
    var spacing = 100.0
    for _ in 0..<40 {
      spacing *= 0.85
      expect(stroke.sample(spacing: spacing, mid: centre), "the pull applies")
      expect(stroke.zoom >= cover, "a Fill stroke never reports fit")
    }
    expectClose(stroke.zoom, cover, 0, "the Fill floor holds")
    // Spread out: the five-cover ceiling holds too.
    for _ in 0..<200 {
      spacing *= 1.1
      expect(stroke.sample(spacing: spacing, mid: centre), "the spread applies")
    }
    expectClose(stroke.zoom, ceiling, 1e-9, "the Fill ceiling holds")
    let limit = limits(stroke.zoom)
    expect(abs(stroke.pan.x) <= limit.x + 1e-9, "pan x stays in its limit")
    expect(abs(stroke.pan.y) <= limit.y + 1e-9, "pan y stays in its limit")
  }

  // MARK: - Reversal at each limit

  private static func reversingAtEachLimitLeavesAtOnce() {
    // The ceiling: one more spread holds, the first pull-back leaves at once.
    var state = step(zoom: ceiling / 2, pan: .zero, from: centre, to: centre, factor: 2.0)
    expectClose(state.zoom, ceiling, 1e-12, "reaches the ceiling")
    var pushed = step(
      zoom: state.zoom, pan: state.pan, from: centre, to: centre, factor: 1.5)
    expectClose(pushed.zoom, ceiling, 0, "the ceiling holds")
    var reversed = step(
      zoom: pushed.zoom, pan: pushed.pan, from: centre, to: centre, factor: 0.9)
    expect(reversed.zoom < ceiling, "the ceiling reversal must move at once")
    expectClose(reversed.zoom, ceiling * 0.9, 1e-12, "the ceiling reversal")
    // The floor: the same in the other direction.
    state = step(zoom: 4.0, pan: .zero, from: centre, to: centre, factor: 0.25)
    expectClose(state.zoom, 1.0, 1e-12, "reaches the floor")
    pushed = step(zoom: state.zoom, pan: state.pan, from: centre, to: centre, factor: 0.5)
    expectClose(pushed.zoom, 1.0, 0, "the floor holds")
    reversed = step(zoom: pushed.zoom, pan: pushed.pan, from: centre, to: centre, factor: 1.1)
    expect(reversed.zoom > 1.0, "the floor reversal must move at once")
    expectClose(reversed.zoom, 1.1, 1e-12, "the floor reversal")
    // The clamp drops the excess instead of banking it: reversing after a
    // clamped push leaves from the boundary, it is not a no-op.
    let overshot = step(
      zoom: ceiling / 2, pan: .zero, from: centre, to: centre, factor: 4.0)
    expectClose(overshot.zoom, ceiling, 0, "the overshoot clamps")
    let back = step(
      zoom: overshot.zoom, pan: overshot.pan, from: centre, to: centre, factor: 0.5)
    expectClose(back.zoom, ceiling * 0.5, 1e-12, "the reversal leaves from the boundary")
    // Each pan edge: pushing holds the edge, the first pull toward the
    // centre moves off it.
    let zoom = 4.0
    let limit = limits(zoom)
    let corners: [(MirrorGeometry.Point, MirrorGeometry.Point)] = [
      (MirrorGeometry.Point(x: limit.x, y: limit.y), MirrorGeometry.Point(x: -10, y: -20)),
      (MirrorGeometry.Point(x: -limit.x, y: -limit.y), MirrorGeometry.Point(x: 10, y: 20)),
    ]
    for (atEdge, pull) in corners {
      let still = step(
        zoom: zoom, pan: atEdge, from: centre,
        to: MirrorGeometry.Point(x: centre.x + atEdge.x * 10, y: centre.y + atEdge.y * 10),
        factor: 1.0)
      expectClose(still.pan.x, atEdge.x, 1e-12, "the edge holds x")
      expectClose(still.pan.y, atEdge.y, 1e-12, "the edge holds y")
      let off = step(
        zoom: still.zoom, pan: still.pan, from: centre,
        to: MirrorGeometry.Point(x: centre.x + pull.x, y: centre.y + pull.y), factor: 1.0)
      expectClose(off.pan.x, atEdge.x + pull.x, 1e-9, "the edge leaves x")
      expectClose(off.pan.y, atEdge.y + pull.y, 1e-9, "the edge leaves y")
    }
  }

  // MARK: - Degenerate inputs

  private static func degenerateInputsSanitize() {
    // A non-positive or non-finite start zoom reads as the floor. A positive
    // zoom below the floor is not pre-clamped here (the next clamp lifts it),
    // and subnormals are left out: their reciprocal can overflow the ratio.
    for bad in [Double.nan, .infinity, -.infinity, 0, -3, Double.leastNormalMagnitude] {
      let after = step(zoom: bad, pan: .zero, from: centre, to: centre, factor: 1.0)
      expectClose(after.zoom, 1.0, 0, "zoom \(bad)")
      expectClose(after.pan.x, 0, 0, "zoom \(bad) centres x")
      expectClose(after.pan.y, 0, 0, "zoom \(bad) centres y")
    }
    // A NaN, zero, negative or infinite factor clamps to the floor: the
    // non-finite product reads as the floor, like every clampScale input.
    // (The stroke never passes one: it guards the spacing first.)
    for bad in [Double.nan, 0, -3, .infinity] {
      let after = step(zoom: 2.0, pan: .zero, from: centre, to: centre, factor: bad)
      expectClose(after.zoom, 1.0, 0, "factor \(bad)")
    }
    let after = step(
      zoom: 2.0, pan: .zero, from: centre, to: centre, factor: ceiling / 2)
    expectClose(after.zoom, ceiling, 0, "a factor landing exactly hits the ceiling")
    // A degenerate drawing refuses a fraction rather than inventing one.
    expect(
      MirrorGeometry.frameFraction(
        point: centre, pane: pane, picture: .zero, zoom: 2, pan: .zero) == nil,
      "a zero picture refuses the inverse")
    expect(
      MirrorGeometry.frameFraction(
        point: centre, pane: pane, picture: picture, zoom: 0, pan: .zero) == nil,
      "a zero zoom refuses the inverse")
    expect(
      MirrorGeometry.frameFraction(
        point: MirrorGeometry.Point(x: .nan, y: 0), pane: pane, picture: picture,
        zoom: 2, pan: .zero) == nil,
      "a NaN point refuses the inverse")
    // A non-finite anchor (focal, pan or start offset) never crashes the
    // step: the zoom stays valid and the pan centres exactly instead of
    // leaking NaN. A poisoned anchor must never be laundered into a pan
    // that merely looks valid.
    for bad in [Double.nan, .infinity, -.infinity] {
      let poisoned: [(String, (zoom: Double, pan: MirrorGeometry.Point))] = [
        ("focal", step(
          zoom: 2.0, pan: .zero, from: MirrorGeometry.Point(x: bad, y: centre.y),
          to: centre, factor: 1.5)),
        ("pan", step(
          zoom: 2.0, pan: .zero, from: centre,
          to: MirrorGeometry.Point(x: centre.x + bad, y: centre.y), factor: 1.5)),
        ("start offset", step(
          zoom: 2.0, pan: MirrorGeometry.Point(x: bad, y: 0), from: centre,
          to: centre, factor: 1.5)),
      ]
      for (anchor, result) in poisoned {
        expect(
          result.zoom.isFinite && result.zoom >= 1 && result.zoom <= ceiling,
          "the zoom stays valid under a non-finite \(anchor)")
        let limit = limits(result.zoom)
        expect(result.pan.x == 0, "a non-finite \(anchor) centres x")
        expect(result.pan.y == 0, "a non-finite \(anchor) centres y")
        expect(
          abs(result.pan.x) <= limit.x && abs(result.pan.y) <= limit.y,
          "the centred pan stays inside the limits")
      }
    }
  }

  // MARK: - Composition equals one step

  /// A small deterministic generator: the probe must print the same thing
  /// on every machine, not depend on the platform's random source.
  private struct Lcg {
    var state: UInt64

    mutating func next() -> Double {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Double(state >> 11) / Double(1 << 53)
    }

    mutating func next(_ lower: Double, _ upper: Double) -> Double {
      lower + (upper - lower) * next()
    }
  }

  private static func interior(_ state: (zoom: Double, pan: MirrorGeometry.Point)) -> Bool {
    let limit = limits(state.zoom)
    return state.zoom > 1 + 1e-9 && state.zoom < ceiling - 1e-9 &&
      abs(state.pan.x) <= limit.x - 1e-9 && abs(state.pan.y) <= limit.y - 1e-9
  }

  private static func unclampedStepsComposeToTheSameStateAsOneStep() {
    var random = Lcg(state: 20261215)
    for index in 0..<300 {
      // Start far above the floor and keep the factors near 1, so every step
      // of the fixture is interior and composition is exact math.
      let start = (
        zoom: 8.0,
        pan: MirrorGeometry.Point(
          x: random.next(-100, 100), y: random.next(-100, 100)))
      let f0 = MirrorGeometry.Point(
        x: random.next(0, pane.width), y: random.next(0, pane.height))
      let k1 = random.next(0.9, 1.1)
      let p1 = MirrorGeometry.Point(x: random.next(-20, 20), y: random.next(-20, 20))
      let k2 = random.next(0.9, 1.1)
      let p2 = MirrorGeometry.Point(x: random.next(-20, 20), y: random.next(-20, 20))
      // The second step's focal is the first one's landing point: the
      // fingers are tracked, not the picture.
      let t1 = MirrorGeometry.Point(x: f0.x + p1.x, y: f0.y + p1.y)
      let t2 = MirrorGeometry.Point(x: t1.x + p2.x, y: t1.y + p2.y)
      let s1 = step(zoom: start.zoom, pan: start.pan, from: f0, to: t1, factor: k1)
      let s2 = step(zoom: s1.zoom, pan: s1.pan, from: t1, to: t2, factor: k2)
      let one = step(zoom: start.zoom, pan: start.pan, from: f0, to: t2, factor: k1 * k2)
      expect(
        interior(s1) && interior(s2) && interior(one),
        "\(index): the fixture must stay unclamped")
      expectClose(s2.zoom, one.zoom, 1e-12, "\(index) zoom")
      expectClose(s2.pan.x, one.pan.x, 1e-9, "\(index) pan x")
      expectClose(s2.pan.y, one.pan.y, 1e-9, "\(index) pan y")
      // The anchor tracks through both steps too.
      guard
        let fraction = MirrorGeometry.frameFraction(
          point: f0, pane: pane, picture: picture, zoom: start.zoom, pan: start.pan)
      else { preconditionFailure("\(index): no fraction") }
      let under = panePointOf(fraction: fraction, zoom: s2.zoom, pan: s2.pan)
      expectClose(under.x, t2.x, 1e-9, "\(index) anchor x")
      expectClose(under.y, t2.y, 1e-9, "\(index) anchor y")
    }
  }
}
