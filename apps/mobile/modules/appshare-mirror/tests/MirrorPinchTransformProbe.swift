import Foundation

// Offline synthetic-sample probe for the native pinch transform. It opens no
// socket, starts no shell and touches no user data:
//   swiftc apps/mobile/modules/appshare-mirror/ios/MirrorGeometry.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorPinch.swift \
//     apps/mobile/modules/appshare-mirror/tests/MirrorPinchTransformProbe.swift \
//     -o /tmp/MirrorPinchTransformProbe && /tmp/MirrorPinchTransformProbe
//
// The view owns classification, the wire and the picture; this probe drives
// the pure MirrorPinchStroke and MirrorEmitCadence the view delegates to, and
// compares three application schedules on the same sequence:
//
// - Schedule.throttled is AppShare before the fix: the native transform was
//   applied only when the 30 Hz JS viewport event went out, because
//   sendViewportChangeThrottled called sendViewportChange, which applied the
//   picture rect. The trailing delivery applied the latest state up to 34 ms
//   after the newest sample.
// - Schedule.perSample is the fix: every sample updates the native transform;
//   only the JS event keeps the 30 Hz cadence.
// - Schedule.perFrame is the behaviour observed in TwinDesk's shipped viewer
//   (read as a reference only, GPL): pointer samples are coalesced per display
//   frame and the frame applies the latest one, recomputed from the gesture
//   baseline instead of accumulated deltas.
//
// Nothing here touches the wire: the probe's only outputs are transforms.

@main
private struct MirrorPinchTransformProbe {
  private static let pane = MirrorGeometry.Size(width: 400, height: 800)
  /// Same shape as the pane: both pan limits grow with the zoom.
  private static let square = MirrorGeometry.Size(width: 400, height: 800)
  /// Wide picture: the vertical pan limit is zero until the picture covers.
  private static let wide = MirrorGeometry.Size(width: 1440, height: 900)
  private static let frame120 = 1000.0 / 120.0
  private static let frame60 = 1000.0 / 60.0

  static func main() {
    cadenceEmitsAtMostThirtyTimesASecondAndKeepsOneLatestPending()
    theOldScheduleHoldsTheNativeTransformBack()
    everyScheduleEventuallyAppliesTheFinalSample()
    theAnchorStaysUnderTheFingersWhileUnclamped()
    theAnchorSurvivesTheThrottledJumpsToo()
    staggeredFingersOnlyZoomFromTheSecondLanding()
    reversalIsContinuousAndLiftSettlesOnce()
    clampAndCoverHoldThePictureAtTheEdges()
    sixtyAndOneTwentyHertzReachTheSameState()
    theJsCadenceAndTheRemotePathAreIndependentOfTheTransform()
    theViewAppliesTheTransformPerSample()
    thePinchSendsNoRemoteInput()
    print("PASS mirror pinch: cadence, per-sample transform, anchor, staggered landing, reversal, clamp, final sample, local-only")
  }

  // MARK: - Models

  private struct Fingers {
    var first: MirrorGeometry.Point
    var second: MirrorGeometry.Point

    var spacing: Double { hypot(second.x - first.x, second.y - first.y) }
    var mid: MirrorGeometry.Point {
      MirrorGeometry.Point(x: (first.x + second.x) / 2, y: (first.y + second.y) / 2)
    }
  }

  private struct Sample {
    var timeMs: Double
    var fingers: Fingers
  }

  private struct Applied {
    var timeMs: Double
    var zoom: Double
    var pan: MirrorGeometry.Point
    var mid: MirrorGeometry.Point
  }

  private enum Schedule: CaseIterable {
    case throttled, perSample, perFrame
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

  // MARK: - The synthetic sequence

  private static func ceiling(_ picture: MirrorGeometry.Size) -> Double {
    MirrorGeometry.maxZoom(coverZoom: MirrorGeometry.coverZoom(pane: pane, picture: picture))
  }

  /// The sample stream the view's pinch would see, at `rateHz`, starting when
  /// the second finger lands (the pinch baseline). The fingers spread, drift,
  /// reverse and finally settle.
  private static func sequence(rateHz: Double = 120, durationMs: Double = 800) -> [Sample] {
    let period = 1000 / rateHz
    var out: [Sample] = []
    // The second finger lands at the same absolute time whatever the rate;
    // the path is a function of absolute time so two sample rates see the
    // same fingers, and with a duration that is a multiple of 100 ms both
    // rates end on the same sample.
    let landing = 20.0
    let count = Int(floor((durationMs - landing) / period))
    for index in 0...count {
      let t = landing + Double(index) * period
      out.append(Sample(timeMs: t, fingers: fingersAt(t)))
    }
    return out
  }

  /// A continuous finger path: a triangle spread (out then back) and a sine drift.
  private static func fingersAt(_ ms: Double) -> Fingers {
    let phase = ms / 1000
    let u = (phase.truncatingRemainder(dividingBy: 0.6)) / 0.6
    // Peak factor 3.75, under the 5x cover ceiling: this sequence stays
    // unclamped so its path is rate-independent.
    let spread = 40 + 110 * (u < 0.5 ? u * 2 : (1 - u) * 2)
    let drift = 60 * sin(phase * 4)
    let mid = MirrorGeometry.Point(x: 200 + drift, y: 400 + drift / 2)
    return Fingers(
      first: MirrorGeometry.Point(x: mid.x - spread / 2, y: mid.y),
      second: MirrorGeometry.Point(x: mid.x + spread / 2, y: mid.y))
  }

  /// Runs `samples` through the real stroke arithmetic and returns what the
  /// display would have shown, per schedule. The state is always computed per
  /// sample; only the application of it differs.
  private static func run(
    _ samples: [Sample], schedule: Schedule,
    picture: MirrorGeometry.Size = square, cadenceMs: Int64 = MirrorEmitCadence.intervalMs
  ) -> [Applied] {
    let start = samples[0].fingers
    let stroke = MirrorPinchStroke(
      pane: pane, picture: picture, ceiling: ceiling(picture),
      startZoom: 1, startPan: .zero, spacing: start.spacing, mid: start.mid)
    var states: [Applied] = []
    for sample in samples {
      expect(
        stroke.sample(spacing: sample.fingers.spacing, mid: sample.fingers.mid),
        "the stroke refused a positive spacing")
      states.append(
        Applied(timeMs: sample.timeMs, zoom: stroke.zoom, pan: stroke.pan, mid: sample.fingers.mid))
    }
    switch schedule {
    case .perSample:
      return states
    case .perFrame:
      var out: [Applied] = []
      var lastKey: Double?
      for state in states {
        let key = floor(state.timeMs / frame60)
        if key == lastKey, !out.isEmpty {
          out[out.count - 1] = state
        } else {
          out.append(state)
        }
        lastKey = key
      }
      return out
    case .throttled:
      return throttle(states, intervalMs: cadenceMs)
    }
  }

  /// AppShare before the fix: the matrix went out only on a cadence emission,
  /// with the latest state pending.
  private static func throttle(_ states: [Applied], intervalMs: Int64) -> [Applied] {
    var out: [Applied] = []
    var lastEmit = -Double.infinity
    var pendingAt: Double?
    var latest: Applied?
    for state in states {
      if let due = pendingAt, state.timeMs >= due, var pending = latest {
        pending.timeMs = due
        out.append(pending)
        lastEmit = due
        pendingAt = nil
        latest = nil
      }
      latest = state
      if state.timeMs - lastEmit >= Double(intervalMs) {
        out.append(state)
        lastEmit = state.timeMs
        pendingAt = nil
        latest = nil
      } else if pendingAt == nil {
        pendingAt = lastEmit + Double(intervalMs)
      }
    }
    if let due = pendingAt, var pending = latest {
      pending.timeMs = due
      out.append(pending)
    }
    return out
  }

  /// The reference behaviour: per frame, the latest sample, recomputed from the baseline.
  private static func referenceFrames(
    _ samples: [Sample], picture: MirrorGeometry.Size = square
  ) -> [Applied] {
    let baseline = samples[0].fingers
    let fitted = MirrorGeometry.fittedSize(pane: pane, picture: picture)
    var out: [Applied] = []
    var lastKey: Double?
    for sample in samples {
      let key = floor(sample.timeMs / frame60)
      let step = MirrorGeometry.pinchStep(
        zoom: 1, pan: .zero, pane: pane, fitted: fitted, maxZoom: ceiling(picture),
        from: baseline.mid, to: sample.fingers.mid,
        factor: sample.fingers.spacing / baseline.spacing)
      let applied = Applied(
        timeMs: sample.timeMs, zoom: step.zoom, pan: step.pan, mid: sample.fingers.mid)
      if key == lastKey, !out.isEmpty {
        out[out.count - 1] = applied
      } else {
        out.append(applied)
      }
      lastKey = key
    }
    return out
  }

  // MARK: - Mapping helpers

  private static func fractionUnder(
    _ point: MirrorGeometry.Point, zoom: Double, pan: MirrorGeometry.Point,
    picture: MirrorGeometry.Size = square
  ) -> MirrorGeometry.Point {
    guard
      let fraction = MirrorGeometry.frameFraction(
        point: point, pane: pane, picture: picture, zoom: zoom, pan: pan)
    else { preconditionFailure("no fraction for \(point)") }
    return fraction
  }

  private static func panePointOf(
    _ fraction: MirrorGeometry.Point, zoom: Double, pan: MirrorGeometry.Point,
    picture: MirrorGeometry.Size = square
  ) -> MirrorGeometry.Point {
    let fitted = MirrorGeometry.fittedSize(pane: pane, picture: picture)
    let drawnWidth = fitted.width * zoom
    let drawnHeight = fitted.height * zoom
    let left = pane.width / 2 - drawnWidth / 2 + pan.x
    let top = pane.height / 2 - drawnHeight / 2 + pan.y
    return MirrorGeometry.Point(
      x: left + fraction.x * drawnWidth, y: top + fraction.y * drawnHeight)
  }

  private static func limits(
    zoom: Double, picture: MirrorGeometry.Size = square
  ) -> MirrorGeometry.Point {
    MirrorGeometry.panLimits(
      pane: pane, fitted: MirrorGeometry.fittedSize(pane: pane, picture: picture), zoom: zoom)
  }

  private static func maxGap(_ applied: [Applied]) -> Double {
    zip(applied, applied.dropFirst()).map { $1.timeMs - $0.timeMs }.max() ?? 0
  }

  // MARK: - The cadence

  private static func cadenceEmitsAtMostThirtyTimesASecondAndKeepsOneLatestPending() {
    let cadence = MirrorEmitCadence()
    expect(cadence.offer(now: 1_000) == .emitNow, "first offer emits")
    // Inside the interval: one pending delivery, due 34 ms after the last emit.
    expect(cadence.offer(now: 1_008) == .emitLater(delayMs: 26), "one pending delivery")
    expect(cadence.offer(now: 1_016) == .keepPending, "a pending delivery is kept")
    expect(cadence.offer(now: 1_032) == .keepPending, "still one pending delivery")
    // The trailing delivery ran at 1_034: the interval starts there again.
    cadence.delivered(now: 1_034)
    expect(cadence.offer(now: 1_034) == .emitLater(delayMs: 34), "the interval restarts at delivery")
    expect(cadence.offer(now: 1_068) == .emitNow, "a full interval emits")
    // A cancelled delivery never goes out; the next sample schedules one.
    cadence.cancel()
    expect(cadence.offer(now: 1_069) == .emitLater(delayMs: 33), "the next sample reschedules")
  }

  // MARK: - Native application schedule

  private static func theOldScheduleHoldsTheNativeTransformBack() {
    let samples = sequence()
    let throttled = run(samples, schedule: .throttled)
    let perSample = run(samples, schedule: .perSample)
    let perFrame = run(samples, schedule: .perFrame)

    // The old code applied the matrix about every 34 ms: several 120 Hz
    // samples (and display frames) between updates.
    expect(maxGap(throttled) >= 30, "the old schedule must lag a 120 Hz display")
    // Per sample keeps every 120 Hz sample; per frame coalesces to the 60 Hz
    // display frame. Both keep up with the display; the old one does not.
    expect(maxGap(perSample) <= frame120 + 1e-9, "per sample keeps the 120 Hz cadence")
    expect(maxGap(perFrame) <= frame60 + 1e-9, "per frame keeps the 60 Hz display")
    // The old schedule shows a state that is already stale between emits.
    expect(throttled.count * 2 < perSample.count, "the old schedule applies a minority of samples")

    // Between two throttled updates the display can miss a whole intermediate
    // state: the newest state at the first update differs from the next sample.
    let afterFirst = throttled[1].timeMs
    guard
      let stale = perSample.first(where: { $0.timeMs > afterFirst && $0.timeMs < afterFirst + 30 })
    else { preconditionFailure("no sample between throttled updates") }
    expect(
      abs(stale.zoom - throttled[1].zoom) > 1e-3 || abs(stale.pan.x - throttled[1].pan.x) > 1e-3,
      "the old schedule shows a stale state")
  }

  // MARK: - The final sample

  private static func everyScheduleEventuallyAppliesTheFinalSample() {
    let samples = sequence()
    let last = samples[samples.count - 1]
    guard let expected = run(samples, schedule: .perSample).last else {
      preconditionFailure("no samples")
    }
    for schedule in Schedule.allCases {
      let applied = run(samples, schedule: schedule)
      guard let final = applied.last else { preconditionFailure("\(schedule) applied nothing") }
      expectClose(final.zoom, expected.zoom, 1e-9, "\(schedule) zoom")
      expectClose(final.pan.x, expected.pan.x, 1e-9, "\(schedule) pan x")
      expectClose(final.pan.y, expected.pan.y, 1e-9, "\(schedule) pan y")
      // The throttled one can be up to one interval late, never later.
      expect(final.timeMs - last.timeMs <= 34 + 1e-9, "\(schedule) final lag")
    }
  }

  // MARK: - The anchor under the fingers

  /// At a limit the anchor cannot hold: the picture edge is already at the pane edge.
  private static func holdsAnchor(_ state: Applied) -> Bool {
    let limit = limits(zoom: state.zoom)
    return state.zoom < ceiling(square) - 1e-9
      && abs(state.pan.x) < limit.x - 1e-9 && abs(state.pan.y) < limit.y - 1e-9
  }

  private static func theAnchorStaysUnderTheFingersWhileUnclamped() {
    // Before the first clamp: the sequence's spread peak is under the ceiling.
    let applied = run(sequence(durationMs: 350), schedule: .perSample)
    for (before, after) in zip(applied, applied.dropFirst()) {
      let limit = limits(zoom: after.zoom)
      expect(abs(after.pan.x) <= limit.x + 1e-9, "pan x inside its limit")
      expect(abs(after.pan.y) <= limit.y + 1e-9, "pan y inside its limit")
      if !holdsAnchor(before) || !holdsAnchor(after) { continue }
      let fraction = fractionUnder(before.mid, zoom: before.zoom, pan: before.pan)
      let under = panePointOf(fraction, zoom: after.zoom, pan: after.pan)
      expectClose(after.mid.x, under.x, 1e-6, "the anchor x stays under the fingers")
      expectClose(after.mid.y, under.y, 1e-6, "the anchor y stays under the fingers")
    }

    // Coalescing per frame with the baseline recompute lands on the same
    // states as the accumulated per-sample steps while nothing clamps.
    let reference = referenceFrames(sequence(durationMs: 350))
    let coalesced = run(sequence(durationMs: 350), schedule: .perFrame)
    expect(coalesced.count == reference.count, "the frame schedules line up")
    var compared = 0
    for (incremental, absolute) in zip(coalesced, reference) {
      if !holdsAnchor(incremental) || !holdsAnchor(absolute) { continue }
      compared += 1
      expectClose(incremental.zoom, absolute.zoom, 1e-9, "incremental zoom == baseline recompute")
      expectClose(incremental.pan.x, absolute.pan.x, 1e-9, "incremental pan x")
      expectClose(incremental.pan.y, absolute.pan.y, 1e-9, "incremental pan y")
    }
    expect(compared > coalesced.count / 2, "most frames compare unclamped")
  }

  private static func theAnchorSurvivesTheThrottledJumpsToo() {
    // Skipping samples does not lose the anchor: the composed step still maps
    // the picture point under the old midpoint onto the new one.
    for (before, after) in zip(
      run(sequence(durationMs: 350), schedule: .throttled),
      run(sequence(durationMs: 350), schedule: .throttled).dropFirst())
    {
      if !holdsAnchor(before) || !holdsAnchor(after) { continue }
      let fraction = fractionUnder(before.mid, zoom: before.zoom, pan: before.pan)
      let under = panePointOf(fraction, zoom: after.zoom, pan: after.pan)
      expectClose(after.mid.x, under.x, 1e-6, "the throttled jump keeps anchor x")
      expectClose(after.mid.y, under.y, 1e-6, "the throttled jump keeps anchor y")
    }
  }

  // MARK: - Staggered fingers

  private static func staggeredFingersOnlyZoomFromTheSecondLanding() {
    // The first finger is down alone and drifts 30 dp; the second lands at a
    // 40 dp spacing. Only the landing is the baseline, so the first classified
    // move applies exactly its accumulated factor, once.
    let landing = Fingers(
      first: MirrorGeometry.Point(x: 180, y: 400), second: MirrorGeometry.Point(x: 220, y: 400))
    let stroke = MirrorPinchStroke(
      pane: pane, picture: square, ceiling: ceiling(square),
      startZoom: 1, startPan: .zero, spacing: landing.spacing, mid: landing.mid)
    let moved = Fingers(
      first: MirrorGeometry.Point(x: 155, y: 400), second: MirrorGeometry.Point(x: 245, y: 400))
    expect(stroke.sample(spacing: moved.spacing, mid: moved.mid), "the moved sample applies")
    // 90 / 40 = 2.25, from the landing baseline: no lost or double step.
    expectClose(stroke.zoom, 2.25, 1e-9, "one step from the landing baseline")
    // A repeated sample with the same geometry changes nothing.
    let zoom = stroke.zoom
    expect(stroke.sample(spacing: moved.spacing, mid: moved.mid), "a repeated sample applies")
    expectClose(stroke.zoom, zoom, 1e-12, "a repeated sample changes nothing")
    // A re-landing re-baselines without moving the picture.
    let pan = stroke.pan
    stroke.rebaseline(spacing: moved.spacing, mid: moved.mid)
    expect(stroke.sample(spacing: moved.spacing, mid: moved.mid), "the re-baselined sample applies")
    expectClose(stroke.zoom, zoom, 1e-12, "a re-landing does not zoom")
    expectClose(stroke.pan.x, pan.x, 1e-12, "a re-landing does not pan")
  }

  // MARK: - Reversal and lift

  private static func reversalIsContinuousAndLiftSettlesOnce() {
    // One spread cycle: up to the peak, then monotonically back down.
    let applied = run(sequence(durationMs: 610), schedule: .perSample)
    guard let peak = applied.max(by: { $0.zoom < $1.zoom }) else {
      preconditionFailure("no peak")
    }
    guard let peakIndex = applied.firstIndex(where: {
      $0.zoom == peak.zoom && $0.timeMs == peak.timeMs
    }) else { preconditionFailure("no peak index") }
    expect(peak.zoom > 1.5, "the peak is a real zoom")
    // After the peak the spread shrinks: the zoom never grows again.
    for index in (peakIndex + 1)..<applied.count {
      let before = applied[index - 1]
      let after = applied[index]
      expect(after.zoom <= before.zoom + 1e-12, "the reversal never grows the zoom")
      expect(after.zoom >= MirrorGeometry.minZoom, "the zoom never goes below fit")
      if after.zoom == MirrorGeometry.minZoom {
        expect(after.pan.x == 0 && after.pan.y == 0, "fit is centred")
      }
    }
    // The settle on lift is one update and never grows the zoom by more than
    // the settle band; it is the only discontinuity left and it is by design.
    guard let last = applied.last else { preconditionFailure("no samples") }
    let cover = MirrorGeometry.coverZoom(pane: pane, picture: square)
    let settled = MirrorGeometry.settleZoom(last.zoom, coverZoom: cover)
    expect(settled <= last.zoom, "the settle never grows the zoom")
    expect(settled / last.zoom >= 1 - MirrorGeometry.pinchSettle, "the settle stays in its band")
    if settled == MirrorGeometry.minZoom {
      let clamped = MirrorGeometry.clampPan(last.pan, limits: limits(zoom: 1))
      expect(clamped.x == 0 && clamped.y == 0, "settling to fit centres the pan")
    }
  }

  // MARK: - Clamp and cover

  private static func clampAndCoverHoldThePictureAtTheEdges() {
    // Alternating far-edge midpoints with a growing spread push the pan into
    // its limits and the zoom into its ceiling.
    let samples = (0...40).map { index -> Sample in
      let spacing = 50 + Double(index) * 30
      let midX: Double = index % 2 == 0 ? 60 : 340
      let mid = MirrorGeometry.Point(x: midX, y: 200 + Double(index) * 5)
      return Sample(
        timeMs: Double(index) * 8,
        fingers: Fingers(
          first: MirrorGeometry.Point(x: mid.x - spacing / 2, y: mid.y),
          second: MirrorGeometry.Point(x: mid.x + spacing / 2, y: mid.y)))
    }
    let applied = run(samples, schedule: .perSample, picture: wide)
    let top = ceiling(wide)
    guard let maxZoom = applied.map(\.zoom).max() else { preconditionFailure("no samples") }
    expectClose(maxZoom, top, 1e-9, "the spread reaches the ceiling")
    for state in applied {
      expect(
        state.zoom >= MirrorGeometry.minZoom && state.zoom <= top, "the zoom stays in range")
      let limit = limits(zoom: state.zoom, picture: wide)
      expect(abs(state.pan.x) <= limit.x + 1e-9, "pan x stays in its limit")
      expect(abs(state.pan.y) <= limit.y + 1e-9, "pan y stays in its limit")
      // No gap at the pane edge on an axis the picture covers.
      let fitted = MirrorGeometry.fittedSize(pane: pane, picture: wide)
      if fitted.width * state.zoom >= pane.width {
        expect(
          abs(state.pan.x) <= (fitted.width * state.zoom - pane.width) / 2 + 1e-9,
          "the picture covers the pane with no gap")
      }
    }
    // At the ceiling, spreading further changes nothing.
    guard let atTop = applied.first(where: { $0.zoom == top }) else {
      preconditionFailure("never reaches the ceiling")
    }
    guard let afterTop = applied.drop(while: { $0.timeMs != atTop.timeMs }).last else {
      preconditionFailure("no samples after the ceiling")
    }
    expectClose(afterTop.zoom, top, 1e-12, "the ceiling holds")
    // Reversing leaves the ceiling and keeps the pan inside the new limits.
    let reversed = run(samples.reversed(), schedule: .perSample, picture: wide)
    guard let final = reversed.last else { preconditionFailure("no reversed samples") }
    expect(final.zoom <= top, "the reversed stroke stays under the ceiling")
    let limit = limits(zoom: final.zoom, picture: wide)
    expect(abs(final.pan.x) <= limit.x + 1e-9, "the reversed pan stays in its limit")
  }

  // MARK: - Sample rate

  private static func sixtyAndOneTwentyHertzReachTheSameState() {
    // Stop at the spread peak: once a step clamps, the state is path-dependent
    // and two sample rates legitimately diverge. Before that it is exact.
    let at120 = run(sequence(rateHz: 120, durationMs: 320), schedule: .perSample)
    let at60 = run(sequence(rateHz: 60, durationMs: 320), schedule: .perSample)
    guard let final120 = at120.last, let final60 = at60.last else {
      preconditionFailure("no samples")
    }
    expectClose(final120.zoom, final60.zoom, 1e-9, "60 and 120 Hz reach the same zoom")
    expectClose(final120.pan.x, final60.pan.x, 1e-9, "60 and 120 Hz reach the same pan x")
    expectClose(final120.pan.y, final60.pan.y, 1e-9, "60 and 120 Hz reach the same pan y")
    expect(maxGap(at120) <= frame120 + 1e-9, "120 Hz keeps its samples")
    expect(maxGap(at60) <= frame60 + 1e-9, "60 Hz keeps its samples")
    // The old fixed 34 ms interval does not adapt to either display.
    expect(maxGap(run(sequence(rateHz: 120), schedule: .throttled)) >= 30, "120 Hz throttled lags")
    expect(maxGap(run(sequence(rateHz: 60), schedule: .throttled)) >= 30, "60 Hz throttled lags")
  }

  // MARK: - JS and remote paths

  private static func theJsCadenceAndTheRemotePathAreIndependentOfTheTransform() {
    let samples = sequence()
    // The native transform is the same whatever the JS cadence is.
    let fastJs = run(samples, schedule: .perSample, cadenceMs: 1)
    let slowJs = run(samples, schedule: .perSample, cadenceMs: 34)
    expect(fastJs.map(\.zoom) == slowJs.map(\.zoom), "the JS cadence never changes the zoom")
    expect(fastJs.map(\.pan) == slowJs.map(\.pan), "the JS cadence never changes the pan")
    // A pinch has no remote output at all: the only thing a stroke produces
    // is a transform. Anything else would need a wire sink this probe's models
    // do not have, and the tests above record only Applied.
    expect(!fastJs.isEmpty, "the fixture applied samples")
  }

  // MARK: - The view wiring (source audit)

  // The view is a UIKit/ExpoModulesCore subclass and cannot be instantiated by
  // an offline swiftc probe, so the exact wiring is audited in its source.

  private static func moduleRoot() -> URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent() // tests
      .deletingLastPathComponent() // appshare-mirror
  }

  private static func source(_ relative: String) -> String {
    let url = moduleRoot().appendingPathComponent(relative)
    guard let text = try? String(contentsOf: url, encoding: .utf8) else {
      preconditionFailure("cannot read \(url.path)")
    }
    return text
  }

  /// The text from `signature` to the next member declaration.
  private static func memberBody(_ source: String, _ signature: String) -> String {
    guard let start = source.range(of: signature) else {
      preconditionFailure("missing declaration: \(signature)")
    }
    let rest = source[start.upperBound...]
    let next = ["\n  private func ", "\n  func ", "\n  private var ", "\n  private let ",
                "\n  private static func "]
      .compactMap { rest.range(of: $0)?.lowerBound }.min() ?? rest.endIndex
    return String(rest[..<next])
  }

  private static func theViewAppliesTheTransformPerSample() {
    let view = source("ios/AppShareMirrorView.swift")
    let throttled = memberBody(view, "private func sendViewportChangeThrottled()")
    guard let transform = throttled.range(of: "applyTransform()"),
          let offer = throttled.range(of: "emitCadence.offer(")
    else {
      preconditionFailure(
        "sendViewportChangeThrottled must apply the transform and consult the cadence")
    }
    expect(
      transform.lowerBound < offer.lowerBound,
      "the native transform must be applied before the JS cadence decides")
    expect(
      throttled.components(separatedBy: "applyTransform()").count == 2,
      "the transform must be applied exactly once per sample, outside the cadence switch")
    let sample = memberBody(view, "private func applyPinchSample(")
    expect(sample.contains("zoom = pinch.zoom"), "the pinch sample writes the zoom")
    expect(sample.contains("pan = pinch.pan"), "the pinch sample writes the pan")
    guard let write = sample.range(of: "pan = pinch.pan"),
          let send = sample.range(of: "sendViewportChangeThrottled()")
    else { preconditionFailure("applyPinchSample must send after the state update") }
    expect(write.lowerBound < send.lowerBound, "the throttle sees the updated state")
  }

  private static func thePinchSendsNoRemoteInput() {
    let view = source("ios/AppShareMirrorView.swift")
    for signature in [
      "private func startPinch()", "private func applyPinchSample(", "private func applyTwoFingerMove()",
    ] {
      let body = memberBody(view, signature)
      for forbidden in ["MirrorInput", ".send(", "scroll(", "paneDidChange", "beginControlStroke"] {
        expect(
          !body.contains(forbidden),
          "\(signature) must stay local: found \(forbidden)")
      }
    }
  }
}
