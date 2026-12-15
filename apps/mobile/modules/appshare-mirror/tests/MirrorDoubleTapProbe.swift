import Foundation

// Offline probe for the Mirror double-tap reset and the mid-zoom rebase (the
// iOS port of the reviewed Android fix). It opens no socket, starts no shell
// and touches no user data:
//   swiftc apps/mobile/modules/appshare-mirror/ios/MirrorGeometry.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorPinch.swift \
//     apps/mobile/modules/appshare-mirror/tests/MirrorDoubleTapProbe.swift \
//     -o /tmp/MirrorDoubleTapProbe && /tmp/MirrorDoubleTapProbe
//
// MirrorDoubleTap and MirrorZoomRebase are the real production models the
// view delegates to: the detector only ever sees taps the existing touch
// classifier committed as taps, and the rebase re-derives the base on the
// new size through the same keep-zoom/clamp-pan rule the focal model holds.
// The view is a UIKit/ExpoModulesCore subclass and cannot be instantiated by
// an offline swiftc probe, so its wiring is audited in the source.

@main
private struct MirrorDoubleTapProbe {
  private static let pane = MirrorGeometry.Size(width: 400, height: 800)
  /// Wide picture: cover 3.2, ceiling 16.
  private static let picture = MirrorGeometry.Size(width: 1440, height: 900)
  private static let cover = MirrorGeometry.coverZoom(pane: pane, picture: picture)
  private static let ceiling = MirrorGeometry.maxZoom(coverZoom: cover)

  static func main() {
    aSingleTapIsNotADouble()
    twoQuickCloseTapsCompleteADouble()
    aCompletingTapConsumesThePair()
    aLateSecondTapStartsAFreshPair()
    theTimeoutIsInclusive()
    aFarSecondTapStartsAFreshPair()
    theSlopIsInclusive()
    cancelForgetsTheFirstTap()
    degeneratePositionsNeverComplete()
    aBackwardsClockStartsAFreshPair()
    fitStaysFitAcrossAFold()
    aZoomSurvivesUnfoldingWithoutAJump()
    rotationKeepsTheZoomAndClampsThePan()
    aFillBaseNeverDropsUnderTheNewCover()
    theCeilingFollowsTheNewCover()
    degenerateZoomsSanitiseToTheFloor()
    aNonFinitePanCentresInsteadOfGoingStale()
    theZoomNeverLeavesItsRange()
    theViewFeedsOnlyCommittedTapsToTheDetector()
    theDoubleTapResetsThroughFitWithNoNewWire()
    theViewForgetsAPendingTapOnAnythingButATap()
    theViewRebasesThroughTheFocalRule()
    aSizeChangeCancelsALiveStrokeFirst()
    print(
      "PASS mirror double-tap: tap/double/pair rules, rebase keeps zoom and clamps pan, view wiring local only")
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

  private static func detector(
    timeoutMs: Int64 = MirrorDoubleTap.timeoutMs, slop: Double = MirrorDoubleTap.slop
  ) -> MirrorDoubleTap {
    MirrorDoubleTap(timeoutMs: timeoutMs, slop: slop)
  }

  // MARK: - Double-tap

  private static func aSingleTapIsNotADouble() {
    expect(!detector().tap(x: 100, y: 200, nowMs: 1_000), "one tap is not a double")
  }

  private static func twoQuickCloseTapsCompleteADouble() {
    let doubleTap = detector()
    expect(!doubleTap.tap(x: 100, y: 200, nowMs: 1_000), "first tap arms, never completes")
    expect(doubleTap.tap(x: 104, y: 203, nowMs: 1_150), "quick close second tap completes")
  }

  private static func aCompletingTapConsumesThePair() {
    let doubleTap = detector()
    expect(!doubleTap.tap(x: 100, y: 200, nowMs: 1_000), "first tap arms")
    expect(doubleTap.tap(x: 100, y: 200, nowMs: 1_100), "second tap completes")
    // A triple tap is tap, double, tap — never double, double.
    expect(!doubleTap.tap(x: 100, y: 200, nowMs: 1_200), "third tap re-arms")
    expect(doubleTap.tap(x: 100, y: 200, nowMs: 1_300), "fourth tap completes again")
  }

  private static func aLateSecondTapStartsAFreshPair() {
    let doubleTap = detector(timeoutMs: 300)
    expect(!doubleTap.tap(x: 100, y: 200, nowMs: 1_000), "first tap arms")
    expect(!doubleTap.tap(x: 100, y: 200, nowMs: 1_301), "a late tap re-arms, never completes")
    expect(doubleTap.tap(x: 100, y: 200, nowMs: 1_400), "the fresh pair still completes")
  }

  private static func theTimeoutIsInclusive() {
    let doubleTap = detector(timeoutMs: 300)
    expect(!doubleTap.tap(x: 100, y: 200, nowMs: 1_000), "first tap arms")
    expect(doubleTap.tap(x: 100, y: 200, nowMs: 1_300), "the boundary millisecond still completes")
  }

  private static func aFarSecondTapStartsAFreshPair() {
    let doubleTap = detector(slop: 24)
    expect(!doubleTap.tap(x: 100, y: 200, nowMs: 1_000), "first tap arms")
    expect(!doubleTap.tap(x: 200, y: 200, nowMs: 1_100), "a far tap re-arms, never completes")
    expect(doubleTap.tap(x: 204, y: 200, nowMs: 1_200), "the fresh pair still completes")
  }

  private static func theSlopIsInclusive() {
    let doubleTap = detector(slop: 24)
    expect(!doubleTap.tap(x: 100, y: 200, nowMs: 1_000), "first tap arms")
    expect(doubleTap.tap(x: 124, y: 200, nowMs: 1_100), "the boundary point still completes")
  }

  private static func cancelForgetsTheFirstTap() {
    let doubleTap = detector()
    expect(!doubleTap.tap(x: 100, y: 200, nowMs: 1_000), "first tap arms")
    doubleTap.cancel()
    expect(!doubleTap.tap(x: 100, y: 200, nowMs: 1_100), "a cancelled pair never completes")
  }

  private static func degeneratePositionsNeverComplete() {
    let doubleTap = detector()
    expect(!doubleTap.tap(x: 100, y: 200, nowMs: 1_000), "first tap arms")
    for bad in [
      (Double.nan, 200.0), (100.0, Double.nan),
      (Double.infinity, 200.0), (100.0, -Double.infinity),
    ] {
      expect(
        !doubleTap.tap(x: bad.0, y: bad.1, nowMs: 1_100),
        "a degenerate second tap (\(bad.0), \(bad.1)) must not complete")
    }
  }

  private static func aBackwardsClockStartsAFreshPair() {
    let doubleTap = detector()
    expect(!doubleTap.tap(x: 100, y: 200, nowMs: 1_000), "first tap arms")
    expect(!doubleTap.tap(x: 100, y: 200, nowMs: 999), "a backwards clock re-arms, never completes")
  }

  // MARK: - Mid-zoom rebase

  private static func rebase(
    zoom: Double, pan: MirrorGeometry.Point = .zero,
    pane: MirrorGeometry.Size? = nil, floor: Double = MirrorGeometry.minZoom,
    ceiling: Double? = nil
  ) -> (zoom: Double, pan: MirrorGeometry.Point) {
    let pane = pane ?? Self.pane
    return MirrorZoomRebase.rebase(
      zoom: zoom, pan: pan, pane: pane, picture: picture,
      floor: floor, ceiling: ceiling ?? Self.ceiling)
  }

  private static func limits(pane: MirrorGeometry.Size, zoom: Double) -> MirrorGeometry.Point {
    MirrorGeometry.panLimits(
      pane: pane, fitted: MirrorGeometry.fittedSize(pane: pane, picture: picture), zoom: zoom)
  }

  private static func fitStaysFitAcrossAFold() {
    // Unfold: the pane doubles in width at the same picture.
    let out = rebase(zoom: MirrorGeometry.minZoom, pane: MirrorGeometry.Size(width: 800, height: 800))
    expectClose(out.zoom, MirrorGeometry.minZoom, 0, "fit stays fit across a fold")
    expectClose(out.pan.x, 0, 0, "fit stays centred across a fold")
    expectClose(out.pan.y, 0, 0, "fit stays centred across a fold")
  }

  private static func aZoomSurvivesUnfoldingWithoutAJump() {
    let unfolded = MirrorGeometry.Size(width: 800, height: 800)
    let out = rebase(zoom: 2, pan: MirrorGeometry.Point(x: 40, y: 60), pane: unfolded)
    expectClose(out.zoom, 2, 1e-12, "unfolding keeps the zoom, never jumps to 1")
    let limit = limits(pane: unfolded, zoom: 2)
    expect(abs(out.pan.x) <= limit.x + 1e-9, "pan x stays in its new limit")
    expect(abs(out.pan.y) <= limit.y + 1e-9, "pan y stays in its new limit")
  }

  private static func rotationKeepsTheZoomAndClampsThePan() {
    let rotated = MirrorGeometry.Size(width: 800, height: 400)
    let out = rebase(zoom: 2.5, pan: MirrorGeometry.Point(x: 500, y: 100), pane: rotated)
    expectClose(out.zoom, 2.5, 1e-12, "rotation keeps the zoom")
    let limit = limits(pane: rotated, zoom: 2.5)
    expectClose(limit.x, 400, 1e-9, "rotation fixture limit")
    expectClose(abs(out.pan.x), limit.x, 1e-9, "an overflowing pan clamps to the new limit")
    expectClose(out.pan.y, 100, 1e-9, "a fitting pan is untouched")
  }

  private static func aFillBaseNeverDropsUnderTheNewCover() {
    // Fold narrower: the new cover grows past the old zoom.
    let folded = MirrorGeometry.Size(width: 300, height: 800)
    let newCover = MirrorGeometry.coverZoom(pane: folded, picture: picture)
    expect(newCover > 2, "the fold must raise the cover")
    let out = rebase(
      zoom: 2, pane: folded, floor: newCover,
      ceiling: MirrorGeometry.maxZoom(coverZoom: newCover))
    expectClose(out.zoom, newCover, 0, "a Fill drawing retargets to the new cover")
  }

  private static func theCeilingFollowsTheNewCover() {
    // Unfold to the picture's own shape: the cover collapses to 1.
    let matched = MirrorGeometry.Size(width: 1440, height: 900)
    let newCover = MirrorGeometry.coverZoom(pane: matched, picture: picture)
    expectClose(newCover, 1, 0, "matching shapes collapse the cover")
    let out = rebase(
      zoom: 12, pane: matched, ceiling: MirrorGeometry.maxZoom(coverZoom: newCover))
    expectClose(out.zoom, MirrorGeometry.maxZoom(coverZoom: newCover), 1e-12, "the ceiling follows the new cover")
  }

  private static func degenerateZoomsSanitiseToTheFloor() {
    for bad in [Double.nan, 0, -2, -Double.infinity, Double.infinity] {
      let fit = rebase(zoom: bad, pan: MirrorGeometry.Point(x: 10, y: 10))
      expectClose(fit.zoom, MirrorGeometry.minZoom, 0, "zoom \(bad) must read the Fit floor")
      expectClose(fit.pan.x, 0, 0, "a floored zoom recentres")
      expectClose(fit.pan.y, 0, 0, "a floored zoom recentres")
      let fill = rebase(zoom: bad, pan: MirrorGeometry.Point(x: 10, y: 10), floor: cover)
      expectClose(fill.zoom, cover, 0, "zoom \(bad) must read the Fill floor")
    }
  }

  private static func aNonFinitePanCentresInsteadOfGoingStale() {
    let out = rebase(
      zoom: 2, pan: MirrorGeometry.Point(x: Double.nan, y: Double.infinity))
    expectClose(out.zoom, 2, 1e-12, "the zoom is kept")
    expectClose(out.pan.x, 0, 0, "a stale pan centres instead")
    expectClose(out.pan.y, 0, 0, "a stale pan centres instead")
  }

  private static func theZoomNeverLeavesItsRange() {
    let panes = [
      MirrorGeometry.Size(width: 400, height: 800),
      MirrorGeometry.Size(width: 800, height: 800),
      MirrorGeometry.Size(width: 800, height: 400),
      MirrorGeometry.Size(width: 300, height: 800),
      MirrorGeometry.Size(width: 1440, height: 900),
    ]
    for pane in panes {
      let newCover = MirrorGeometry.coverZoom(pane: pane, picture: picture)
      let newCeiling = MirrorGeometry.maxZoom(coverZoom: newCover)
      for floor in [MirrorGeometry.minZoom, newCover] {
        for zoom in [1.0, 1.5, newCover, 4.0, newCeiling, newCeiling * 2] {
          let out = rebase(
            zoom: zoom, pan: MirrorGeometry.Point(x: 30, y: -40),
            pane: pane, floor: floor, ceiling: newCeiling)
          expect(out.zoom >= floor - 1e-12, "zoom \(zoom) on \(pane) fell to \(out.zoom)")
          expect(out.zoom <= newCeiling + 1e-12, "zoom \(zoom) on \(pane) escaped to \(out.zoom)")
          let limit = limits(pane: pane, zoom: out.zoom)
          expect(abs(out.pan.x) <= limit.x + 1e-9, "pan x stays in its limit")
          expect(abs(out.pan.y) <= limit.y + 1e-9, "pan y stays in its limit")
        }
      }
    }
  }

  // MARK: - The view wiring (source audit)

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

  /// The body of the first declaration containing `signature`, brace-matched.
  private static func body(_ source: String, _ signature: String) -> String {
    guard let start = source.range(of: signature) else {
      preconditionFailure("missing declaration: \(signature)")
    }
    guard let open = source[start.upperBound...].firstIndex(of: "{") else {
      preconditionFailure("missing body: \(signature)")
    }
    var depth = 0
    var index = open
    while index < source.endIndex {
      switch source[index] {
      case "{":
        depth += 1
      case "}":
        depth -= 1
        if depth == 0 {
          return String(source[source.index(after: open)..<index])
        }
      default:
        break
      }
      index = source.index(after: index)
    }
    preconditionFailure("unbalanced body: \(signature)")
  }

  private static func theViewFeedsOnlyCommittedTapsToTheDetector() {
    let view = source("ios/AppShareMirrorView.swift")
    let lift = body(view, "private func liftTransition(")
    expect(
      lift.contains("sendTap()"),
      "liftTransition must send the tap through the existing tap path first")
    expect(
      lift.contains("noteDoubleTap("),
      "liftTransition must feed the detector only for committed taps")
    expect(
      lift.contains("panAnchor == at"),
      "a stationary view-only lift still completes a double-tap, a letterbox one never does")
    expect(
      view.contains("private func sendTap() -> Bool"),
      "sendTap must report whether a tap was actually sent")
  }

  private static func theDoubleTapResetsThroughFitWithNoNewWire() {
    let view = source("ios/AppShareMirrorView.swift")
    let note = body(view, "private func noteDoubleTap(")
    expect(
      note.contains("doubleTap.tap("),
      "noteDoubleTap must consult the pure detector")
    expect(
      note.contains("fit(animated:"),
      "the reset goes through the existing Fit path")
    expect(
      note.contains("MirrorGeometry.minZoom"),
      "at Fit there is nothing to reset")
    for forbidden in ["MirrorInput", ".send(", "paneDidChange", "beginControlStroke"] {
      expect(
        !note.contains(forbidden),
        "noteDoubleTap must send no wire message: found \(forbidden)")
    }
  }

  private static func theViewForgetsAPendingTapOnAnythingButATap() {
    let view = source("ios/AppShareMirrorView.swift")
    expect(
      body(view, "private func cancelStroke(").contains("doubleTap.cancel()"),
      "a three-finger cancel forgets the first tap")
    expect(
      body(view, "private func discardGesture(").contains("doubleTap.cancel()"),
      "a discarded drawing forgets the first tap")
    expect(
      body(view, "override func touchesCancelled(").contains("doubleTap.cancel()"),
      "a system cancel forgets the first tap")
  }

  private static func theViewRebasesThroughTheFocalRule() {
    let view = source("ios/AppShareMirrorView.swift")
    let resolve = body(view, "private func resolveGeometry(")
    expect(
      resolve.contains("MirrorZoomRebase.rebase("),
      "a resize must re-derive the base through the rebase, or a fold leaves a stale base and a jump")
    expect(
      resolve.contains("MirrorBaseScale.fill"),
      "a resize must keep flooring a Fill drawing at the new cover")
  }

  private static func aSizeChangeCancelsALiveStrokeFirst() {
    let view = source("ios/AppShareMirrorView.swift")
    expect(
      body(view, "override func layoutSubviews(").contains("cancelLiveStroke()"),
      "a fold or rotation with fingers down must cancel the stroke before the rebase, " +
        "or the frozen base goes stale mid-gesture")
  }
}
