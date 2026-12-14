import Foundation

// Offline probe for the pure focal-zoom model: the Swift port of the Kotlin
// JVM suite. It opens no socket, starts no shell and touches no user data:
//   swiftc apps/mobile/modules/appshare-mirror/focal/MirrorFocalZoom.swift \
//     apps/mobile/modules/appshare-mirror/focal/MirrorFocalZoomProbe.swift \
//     -o /tmp/MirrorFocalZoomProbe && /tmp/MirrorFocalZoomProbe
//
// Each check mirrors a Kotlin `@Test` in `MirrorFocalZoomTest.kt` on the same
// seeds, so the two ports pin each other: focal invariance, composition,
// clamp continuity, round-trips, base-scale and resize behaviour, degeneracy.

@main
private struct MirrorFocalZoomProbe {
  private static let view = MirrorFocalZoom.Size(width: 400, height: 800)
  private static let content = MirrorFocalZoom.Size(width: 1440, height: 900)
  private static var fitBase: Double {
    min(view.width / content.width, view.height / content.height)
  }
  private static var fillBase: Double {
    max(view.width / content.width, view.height / content.height)
  }
  private static var cover: Double { fillBase / fitBase }
  private static var ceiling: Double { cover * 5 }

  private static func ctx(base: Double? = nil) -> MirrorFocalZoom.Context {
    MirrorFocalZoom.Context(
      view: view, content: content, baseScale: base ?? fitBase, maxScale: ceiling)
  }

  /// Deterministic generator: the probe reproduces run to run.
  private struct LCG {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> Double {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Double(state >> 11) / Double(1 << 53)
    }
    mutating func range(_ lo: Double, _ hi: Double) -> Double {
      lo + next() * (hi - lo)
    }
  }

  static func main() {
    focalPointStaysFixedOnRandomSequences()
    pureScaleLeavesTheFocalPointFixed()
    successiveStepsComposeToOneBaselineStep()
    clampTransitionsAreContinuous()
    inverseRoundTripsPointsWithinTolerance()
    baseScaleChangePreservesGestureZoom()
    sameGestureReachesSameZoomUnderFitAndFill()
    resizeKeepsTheLogicalZoom()
    degenerateInputsStayTotal()
    print("PASS mirror focal zoom: invariance, composition, clamp, round-trip, base, resize, degenerate")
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

  private static func unclamped(_ state: MirrorFocalZoom.State, _ c: MirrorFocalZoom.Context) -> Bool {
    if state.gestureZoom <= c.minScale + 1e-9 || state.gestureZoom >= c.maxScale - 1e-9 { return false }
    let limits = MirrorFocalZoom.panLimits(
      view: c.view, content: c.content, baseScale: c.baseScale, gestureZoom: state.gestureZoom)
    return abs(state.offset.x) < limits.x - 1e-9 && abs(state.offset.y) < limits.y - 1e-9
  }

  // MARK: - The checks

  private static func focalPointStaysFixedOnRandomSequences() {
    let c = ctx()
    var random = LCG(seed: 20261214)
    var compared = 0
    for _ in 0..<40 {
      var state = MirrorFocalZoom.State(
        gestureZoom: random.range(1.2, 5.0),
        offset: MirrorFocalZoom.Point(x: random.range(-40, 40), y: random.range(-120, 120)))
      state = MirrorFocalZoom.withViewSize(state, ctx: c, newView: view)
      var focal = MirrorFocalZoom.Point(x: random.range(60, 340), y: random.range(100, 700))
      for step in 0..<60 {
        let factor = 1 + (random.next() - 0.5) * 0.16
        let pan = MirrorFocalZoom.Point(x: random.range(-15, 15), y: random.range(-15, 15))
        let before = MirrorFocalZoom.inverse(focal, state: state, ctx: c)
        let after = MirrorFocalZoom.step(state, focal: focal, factor: factor, pan: pan, ctx: c)
        let to = MirrorFocalZoom.Point(x: focal.x + pan.x, y: focal.y + pan.y)
        if let before, unclamped(state, c), unclamped(after, c) {
          guard let held = MirrorFocalZoom.inverse(to, state: after, ctx: c) else {
            preconditionFailure("step \(step): degenerate inverse")
          }
          expectClose(held.x, before.x, 1e-9, "step \(step) x")
          expectClose(held.y, before.y, 1e-9, "step \(step) y")
          compared += 1
        }
        state = after
        focal = to
      }
      expect(state.gestureZoom >= c.minScale && state.gestureZoom <= c.maxScale, "zoom stays in range")
      let limits = MirrorFocalZoom.panLimits(
        view: c.view, content: c.content, baseScale: c.baseScale, gestureZoom: state.gestureZoom)
      expect(abs(state.offset.x) <= limits.x + 1e-9, "pan x stays in its limit")
      expect(abs(state.offset.y) <= limits.y + 1e-9, "pan y stays in its limit")
    }
    expect(compared >= 500, "most steps must compare unclamped, got \(compared)")
  }

  private static func pureScaleLeavesTheFocalPointFixed() {
    let c = ctx()
    var random = LCG(seed: 77)
    for _ in 0..<100 {
      let raw = MirrorFocalZoom.State(
        gestureZoom: random.range(1.1, 10.0),
        offset: MirrorFocalZoom.Point(x: random.range(-100, 100), y: random.range(-300, 300)))
      let clamped = MirrorFocalZoom.withViewSize(raw, ctx: c, newView: view)
      let focal = MirrorFocalZoom.Point(x: random.range(0, 400), y: random.range(0, 800))
      let factor = random.range(0.5, 1.8)
      let before = MirrorFocalZoom.inverse(focal, state: clamped, ctx: c)
      let after = MirrorFocalZoom.step(
        clamped, focal: focal, factor: factor, pan: MirrorFocalZoom.Point(x: 0, y: 0), ctx: c)
      if let before, unclamped(clamped, c), unclamped(after, c) {
        guard let held = MirrorFocalZoom.inverse(focal, state: after, ctx: c) else {
          preconditionFailure("degenerate inverse")
        }
        expectClose(held.x, before.x, 1e-9, "pure scale x")
        expectClose(held.y, before.y, 1e-9, "pure scale y")
      }
    }
  }

  private static func successiveStepsComposeToOneBaselineStep() {
    let square = MirrorFocalZoom.Size(width: 400, height: 800)
    let base = min(view.width / square.width, view.height / square.height)
    let c = MirrorFocalZoom.Context(view: view, content: square, baseScale: base, maxScale: ceiling)
    var random = LCG(seed: 4242)
    var compared = 0
    for trial in 0..<40 {
      let start = MirrorFocalZoom.State(
        gestureZoom: random.range(2.5, 4.5),
        offset: MirrorFocalZoom.Point(x: random.range(-30, 30), y: random.range(-100, 100)))
      let first = MirrorFocalZoom.Point(x: random.range(80, 320), y: random.range(150, 650))
      let count = 2 + Int(random.next() * 7)
      var sequential = start
      var focal = first
      var totalFactor = 1.0
      var totalPan = MirrorFocalZoom.Point(x: 0, y: 0)
      var clamped = !unclamped(start, c)
      for _ in 0..<count {
        let factor = 1 + (random.next() - 0.5) * 0.08
        let pan = MirrorFocalZoom.Point(x: random.range(-6, 6), y: random.range(-6, 6))
        sequential = MirrorFocalZoom.step(sequential, focal: focal, factor: factor, pan: pan, ctx: c)
        if !unclamped(sequential, c) { clamped = true }
        totalFactor *= factor
        totalPan = MirrorFocalZoom.Point(x: totalPan.x + pan.x, y: totalPan.y + pan.y)
        focal = MirrorFocalZoom.Point(x: focal.x + pan.x, y: focal.y + pan.y)
      }
      if clamped { continue }
      expect(unclamped(sequential, c), "trial \(trial) must stay unclamped")
      let baseline = MirrorFocalZoom.step(start, focal: first, factor: totalFactor, pan: totalPan, ctx: c)
      expectClose(baseline.gestureZoom, sequential.gestureZoom, 1e-9, "trial \(trial) zoom")
      expectClose(baseline.offset.x, sequential.offset.x, 1e-9, "trial \(trial) pan x")
      expectClose(baseline.offset.y, sequential.offset.y, 1e-9, "trial \(trial) pan y")
      compared += 1
    }
    expect(compared >= 20, "most trials must compare, got \(compared)")
  }

  private static func clampTransitionsAreContinuous() {
    let c = ctx()
    let focal = MirrorFocalZoom.Point(x: 300, y: 600)
    let zero = MirrorFocalZoom.Point(x: 0, y: 0)
    let start = MirrorFocalZoom.State(gestureZoom: 8, offset: MirrorFocalZoom.Point(x: 10, y: -40))

    var previous = MirrorFocalZoom.step(start, focal: focal, factor: 1, pan: zero, ctx: c)
    for i in 1...200 {
      let factor = 1 + Double(i) * 0.01
      let next = MirrorFocalZoom.step(start, focal: focal, factor: factor, pan: zero, ctx: c)
      expectClose(next.gestureZoom, min(8 * factor, ceiling), 1e-12, "sweep \(i) zoom")
      expect(abs(next.gestureZoom - previous.gestureZoom) <= 0.08 + 1e-9, "sweep \(i) zoom jump")
      let armX = abs(focal.x - 200 - start.offset.x)
      let armY = abs(focal.y - 400 - start.offset.y)
      expect(abs(next.offset.x - previous.offset.x) <= armX * 0.01 + 1e-6, "sweep \(i) pan jump")
      expect(abs(next.offset.y - previous.offset.y) <= armY * 0.01 + 1e-6, "sweep \(i) pan y jump")
      previous = next
    }

    let top = MirrorFocalZoom.step(start, focal: focal, factor: 4, pan: zero, ctx: c)
    expectClose(top.gestureZoom, ceiling, 1e-12, "ceiling")
    let held = MirrorFocalZoom.step(top, focal: focal, factor: 2, pan: zero, ctx: c)
    expect(held.gestureZoom == top.gestureZoom, "the ceiling holds the zoom")
    expect(held.offset.x == top.offset.x && held.offset.y == top.offset.y, "the ceiling holds the pan")

    let reversed = MirrorFocalZoom.step(top, focal: focal, factor: 0.5, pan: zero, ctx: c)
    expectClose(reversed.gestureZoom, ceiling * 0.5, 1e-12, "reversal leaves at once")

    let low = MirrorFocalZoom.State(gestureZoom: 1.5, offset: MirrorFocalZoom.Point(x: 0, y: 0))
    let floored = MirrorFocalZoom.step(low, focal: focal, factor: 0.1, pan: zero, ctx: c)
    expect(floored.gestureZoom == c.minScale, "the floor holds")
    expect(floored.offset.x == 0 && floored.offset.y == 0, "the floor centres")
    let lifted = MirrorFocalZoom.step(floored, focal: focal, factor: 2, pan: zero, ctx: c)
    expectClose(lifted.gestureZoom, 2, 1e-12, "the floor lifts at once")
  }

  private static func inverseRoundTripsPointsWithinTolerance() {
    let c = ctx()
    let states = [
      MirrorFocalZoom.initial(),
      MirrorFocalZoom.State(gestureZoom: 2.5, offset: MirrorFocalZoom.Point(x: 30, y: -80)),
      MirrorFocalZoom.State(gestureZoom: ceiling, offset: MirrorFocalZoom.Point(x: 0, y: 200)),
    ]
    let viewXs = [-50.0, 0, 137, 400, 450.0]
    let viewYs = [-50.0, 0, 513, 800, 850.0]
    for (si, state) in states.enumerated() {
      let clamped = MirrorFocalZoom.withViewSize(state, ctx: c, newView: view)
      for x in viewXs {
        for y in viewYs {
          let viewPoint = MirrorFocalZoom.Point(x: x, y: y)
          guard let fraction = MirrorFocalZoom.inverse(viewPoint, state: clamped, ctx: c) else {
            preconditionFailure("state \(si) view (\(x), \(y)): no fraction")
          }
          guard let back = MirrorFocalZoom.forward(fraction, state: clamped, ctx: c) else {
            preconditionFailure("state \(si) view (\(x), \(y)): no way back")
          }
          expectClose(back.x, x, 1e-9, "state \(si) round-trip x (\(x), \(y))")
          expectClose(back.y, y, 1e-9, "state \(si) round-trip y (\(x), \(y))")
        }
      }
      for fx in [-0.2, 0.0, 0.25, 0.5, 0.75, 1.0, 1.2] {
        for fy in [-0.2, 0.0, 0.25, 0.5, 0.75, 1.0, 1.2] {
          let fraction = MirrorFocalZoom.Point(x: fx, y: fy)
          guard let viewPoint = MirrorFocalZoom.forward(fraction, state: clamped, ctx: c) else {
            preconditionFailure("state \(si) forward (\(fx), \(fy))")
          }
          guard let back = MirrorFocalZoom.inverse(viewPoint, state: clamped, ctx: c) else {
            preconditionFailure("state \(si) inverse (\(fx), \(fy))")
          }
          expectClose(back.x, fx, 1e-12, "state \(si) fraction x (\(fx), \(fy))")
          expectClose(back.y, fy, 1e-12, "state \(si) fraction y (\(fx), \(fy))")
        }
      }
    }
  }

  private static func baseScaleChangePreservesGestureZoom() {
    let fit = ctx(base: fitBase)
    let fill = ctx(base: fillBase)
    var random = LCG(seed: 9001)
    for trial in 0..<25 {
      var state = MirrorFocalZoom.initial()
      var focal = MirrorFocalZoom.Point(x: 200, y: 400)
      for _ in 0..<10 {
        let factor = 1 + (random.next() - 0.5) * 0.2
        let pan = MirrorFocalZoom.Point(x: random.range(-10, 10), y: random.range(-10, 10))
        state = MirrorFocalZoom.step(state, focal: focal, factor: factor, pan: pan, ctx: fit)
        focal = MirrorFocalZoom.Point(x: focal.x + pan.x, y: focal.y + pan.y)
      }
      let moved = MirrorFocalZoom.withBaseScale(state, ctx: fit, newBaseScale: fillBase)
      expect(moved.gestureZoom == state.gestureZoom, "trial \(trial) zoom")
      let limits = MirrorFocalZoom.panLimits(
        view: fill.view, content: fill.content, baseScale: fillBase, gestureZoom: moved.gestureZoom)
      expect(abs(moved.offset.x) <= limits.x + 1e-9, "trial \(trial) pan x")
      expect(abs(moved.offset.y) <= limits.y + 1e-9, "trial \(trial) pan y")
      guard let centre = MirrorFocalZoom.forward(
        MirrorFocalZoom.Point(x: 0.5, y: 0.5), state: moved, ctx: fill)
      else { preconditionFailure("trial \(trial): no centre") }
      expectClose(centre.x, 400 / 2 + moved.offset.x, 1e-9, "trial \(trial) centre x")
      expectClose(centre.y, 800 / 2 + moved.offset.y, 1e-9, "trial \(trial) centre y")
      let probe = MirrorFocalZoom.Point(x: 123, y: 456)
      guard let fraction = MirrorFocalZoom.inverse(probe, state: moved, ctx: fill),
            let back = MirrorFocalZoom.forward(fraction, state: moved, ctx: fill)
      else { preconditionFailure("trial \(trial): no round-trip") }
      expectClose(back.x, probe.x, 1e-9, "trial \(trial) round-trip x")
      expectClose(back.y, probe.y, 1e-9, "trial \(trial) round-trip y")
    }
  }

  private static func sameGestureReachesSameZoomUnderFitAndFill() {
    let fit = ctx(base: fitBase)
    let fill = ctx(base: fillBase)
    var random = LCG(seed: 31337)
    var fitState = MirrorFocalZoom.initial()
    var fillState = MirrorFocalZoom.initial()
    var focal = MirrorFocalZoom.Point(x: 200, y: 400)
    for step in 0..<30 {
      let factor = 1 + (random.next() - 0.5) * 0.12
      let pan = MirrorFocalZoom.Point(x: random.range(-8, 8), y: random.range(-8, 8))
      fitState = MirrorFocalZoom.step(fitState, focal: focal, factor: factor, pan: pan, ctx: fit)
      fillState = MirrorFocalZoom.step(fillState, focal: focal, factor: factor, pan: pan, ctx: fill)
      expect(fitState.gestureZoom == fillState.gestureZoom, "step \(step) zoom")
      focal = MirrorFocalZoom.Point(x: focal.x + pan.x, y: focal.y + pan.y)
    }
  }

  private static func resizeKeepsTheLogicalZoom() {
    let c = ctx()
    let folded = MirrorFocalZoom.Size(width: 800, height: 400)
    let foldedCtx = MirrorFocalZoom.Context(
      view: folded, content: content, baseScale: fitBase, maxScale: ceiling)
    var random = LCG(seed: 555)
    for trial in 0..<25 {
      var state = MirrorFocalZoom.initial()
      var focal = MirrorFocalZoom.Point(x: 200, y: 400)
      for _ in 0..<8 {
        let factor = 1 + (random.next() - 0.5) * 0.2
        let pan = MirrorFocalZoom.Point(x: random.range(-10, 10), y: random.range(-10, 10))
        state = MirrorFocalZoom.step(state, focal: focal, factor: factor, pan: pan, ctx: c)
        focal = MirrorFocalZoom.Point(x: focal.x + pan.x, y: focal.y + pan.y)
      }
      let resized = MirrorFocalZoom.withViewSize(state, ctx: c, newView: folded)
      expect(resized.gestureZoom == state.gestureZoom, "trial \(trial) zoom")
      let limits = MirrorFocalZoom.panLimits(
        view: folded, content: content, baseScale: fitBase, gestureZoom: resized.gestureZoom)
      expect(abs(resized.offset.x) <= limits.x + 1e-9, "trial \(trial) pan x")
      expect(abs(resized.offset.y) <= limits.y + 1e-9, "trial \(trial) pan y")
      guard let centre = MirrorFocalZoom.forward(
        MirrorFocalZoom.Point(x: 0.5, y: 0.5), state: resized, ctx: foldedCtx)
      else { preconditionFailure("trial \(trial): no centre") }
      expectClose(centre.x, folded.width / 2 + resized.offset.x, 1e-9, "trial \(trial) centre x")
      expectClose(centre.y, folded.height / 2 + resized.offset.y, 1e-9, "trial \(trial) centre y")
      let probe = MirrorFocalZoom.Point(x: 600, y: 123)
      guard let fraction = MirrorFocalZoom.inverse(probe, state: resized, ctx: foldedCtx),
            let back = MirrorFocalZoom.forward(fraction, state: resized, ctx: foldedCtx)
      else { preconditionFailure("trial \(trial): no round-trip") }
      expectClose(back.x, probe.x, 1e-9, "trial \(trial) round-trip x")
      expectClose(back.y, probe.y, 1e-9, "trial \(trial) round-trip y")
    }
  }

  private static func degenerateInputsStayTotal() {
    let c = ctx()
    let state = MirrorFocalZoom.State(gestureZoom: 2, offset: MirrorFocalZoom.Point(x: 20, y: -30))
    let focal = MirrorFocalZoom.Point(x: 200, y: 400)
    let pan = MirrorFocalZoom.Point(x: 5, y: -7)
    for bad in [0.0, -1.5, Double.nan, Double.infinity] {
      let next = MirrorFocalZoom.step(state, focal: focal, factor: bad, pan: pan, ctx: c)
      expect(next.gestureZoom == state.gestureZoom, "factor \(bad) zoom")
      expect(next.offset.x.isFinite && next.offset.y.isFinite, "factor \(bad) finite")
    }
    let empty = MirrorFocalZoom.Context(
      view: view, content: MirrorFocalZoom.Size(width: 0, height: 900),
      baseScale: fitBase, maxScale: ceiling)
    expect(MirrorFocalZoom.inverse(focal, state: state, ctx: empty) == nil, "empty content: no inverse")
    expect(
      MirrorFocalZoom.forward(MirrorFocalZoom.Point(x: 0.5, y: 0.5), state: state, ctx: empty) == nil,
      "empty content: no forward")
    let limits = MirrorFocalZoom.panLimits(
      view: empty.view, content: empty.content, baseScale: empty.baseScale, gestureZoom: 3)
    expect(limits.x == 0, "empty content centres x")
    let poisoned = MirrorFocalZoom.step(
      MirrorFocalZoom.State(gestureZoom: Double.nan, offset: MirrorFocalZoom.Point(x: 1, y: 2)),
      focal: focal, factor: 1.5, pan: MirrorFocalZoom.Point(x: 0, y: 0), ctx: c)
    expectClose(poisoned.gestureZoom, c.minScale * 1.5, 1e-12, "a NaN zoom sanitises to the floor")
    expect(poisoned.offset.x.isFinite && poisoned.offset.y.isFinite, "sanitised pan is finite")
  }
}
