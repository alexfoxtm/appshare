import Foundation

// Offline probe for Fit/Fill as a frozen base scale on iOS (no device, no
// socket, no shell, no user data):
//   swiftc apps/mobile/modules/appshare-mirror/ios/MirrorGeometry.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorPinch.swift \
//     apps/mobile/modules/appshare-mirror/tests/MirrorBaseScaleProbe.swift \
//     -o /tmp/MirrorBaseScaleProbe && /tmp/MirrorBaseScaleProbe
//
// The base is a mode, never a reading of the zoom: Fit draws at the whole
// frame (gesture zoom 1), Fill at the cover. A stroke freezes one of them and
// the gesture magnifies on top without ever toggling it. This is the iOS
// counterpart of the Android MirrorBaseScaleTest:
//
// - a Fill stroke floors at the cover from its first sample, so it can never
//   report fit, and a stale fit zoom clamps up to the cover;
// - a Fit stroke crosses the cover and keeps its Fit base, and Fit is the way
//   back exactly;
// - the settle is the gesture factor against the frozen base (low band only),
//   not the absolute cover snap;
// - matching shapes collapse the Fill floor onto Fit;
// - consecutive strokes freeze whatever base the switch left;
// - off-centre focal points with a real pan lock the anchor math and the
//   clamp-before-anchor order, including a stale start below the floor;
// - the pure commands and resolver the view delegates to are checked by
//   value, not by token.
//
// The view is a UIKit/ExpoModulesCore subclass and cannot be instantiated by
// an offline swiftc probe, so its wiring is audited in the source, the way
// MirrorPinchTransformProbe does it.

@main
private struct MirrorBaseScaleProbe {
  private static let pane = MirrorGeometry.Size(width: 400, height: 800)
  /// Square to the pane: cover 1, both pan limits grow with the zoom.
  private static let square = MirrorGeometry.Size(width: 400, height: 800)
  /// Wide picture: cover 3.2, ceiling 16.
  private static let wide = MirrorGeometry.Size(width: 1440, height: 900)
  private static let cover = MirrorGeometry.coverZoom(pane: pane, picture: wide)
  private static let ceiling = MirrorGeometry.maxZoom(coverZoom: cover)
  private static let mid = MirrorGeometry.Point(x: 200, y: 400)

  static func main() {
    aFillStrokeFloorsAtTheCoverAndNeverReportsFit()
    aFillStrokeSanitizesAStaleFitZoomUpToTheCover()
    aFitStrokeCrossingTheCoverKeepsItsBase()
    theSettleRestsAtTheBaseInsideTheLowBandAndStaysOtherwise()
    matchingShapesCollapseTheFillFloorOntoFit()
    consecutiveStrokesFreezeWhateverBaseTheSwitchLeft()
    theBaseFloorIsTheMode()
    offCentreFocalPointsKeepTheAnchor()
    theFloorClampsBeforeTheAnchorMath()
    aStaleStartBelowTheFloorClampsUp()
    theViewFreezesItsBaseIntoEveryStroke()
    theViewSettlesTheGestureFactorAgainstTheBase()
    theViewFloorsCommandsAndResizesAtTheBase()
    theViewMovesTheBaseOnlyThroughTheSwitchAndNewShares()
    theViewReportsTheModeNotAnEqualityOfNumbers()
    theViewDrawsFillThroughTheCoverRule()
    print(
      "PASS mirror base scale: Fill floors at cover, Fit crossing keeps Fit, "
        + "factor settle, re-derive, off-centre anchor, degenerate, cover rect")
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

  private static func stroke(
    _ base: MirrorBaseScale,
    startZoom: Double,
    spacing: Double = 100,
    at: MirrorGeometry.Point? = nil,
    pan: MirrorGeometry.Point = .zero,
    picture: MirrorGeometry.Size? = nil,
    view: MirrorGeometry.Size? = nil
  ) -> MirrorPinchStroke {
    let view = view ?? pane
    let picture = picture ?? wide
    return MirrorPinchStroke(
      pane: view, picture: picture,
      ceiling: MirrorGeometry.maxZoom(
        coverZoom: MirrorGeometry.coverZoom(pane: view, picture: picture)),
      startZoom: startZoom, startPan: pan, spacing: spacing, mid: at ?? mid, base: base)
  }

  /// The documented one-step anchor formula, independent of the stroke:
  /// `next` is given, so the probe decides the ratio the contract requires.
  private static func anchored(
    zoom: Double, pan: MirrorGeometry.Point, next: Double,
    from: MirrorGeometry.Point, to: MirrorGeometry.Point,
    picture: MirrorGeometry.Size? = nil
  ) -> (zoom: Double, pan: MirrorGeometry.Point) {
    let picture = picture ?? wide
    let ratio = next / zoom
    let cx = pane.width / 2
    let cy = pane.height / 2
    let raw = MirrorGeometry.Point(
      x: to.x - cx - (from.x - cx - pan.x) * ratio,
      y: to.y - cy - (from.y - cy - pan.y) * ratio)
    let fitted = MirrorGeometry.fittedSize(pane: pane, picture: picture)
    return (
      next,
      MirrorGeometry.clampPan(
        raw, limits: MirrorGeometry.panLimits(pane: pane, fitted: fitted, zoom: next)))
  }

  // MARK: - A Fill stroke floors at the cover and stays Fill

  private static func aFillStrokeFloorsAtTheCoverAndNeverReportsFit() {
    let fill = stroke(.fill, startZoom: cover)
    expect(fill.base == .fill, "the switch's base freezes into the stroke")
    expectClose(fill.floor, cover, 0, "a Fill stroke floors at the cover")
    // Pull in hard: every sample stays at or above the cover.
    var spacing = 100.0
    for step in 0..<40 {
      spacing *= 0.85
      expect(fill.sample(spacing: spacing, mid: mid), "step \(step) applies")
      expect(fill.zoom >= cover, "zoom \(fill.zoom) under the cover at step \(step)")
    }
    expectClose(fill.zoom, cover, 0, "the floor holds exactly")
    expect(fill.zoom > MirrorGeometry.minZoom, "a Fill stroke never reports fit")
    let limit = MirrorGeometry.panLimits(
      pane: pane, fitted: MirrorGeometry.fittedSize(pane: pane, picture: wide), zoom: fill.zoom)
    expect(abs(fill.pan.x) <= limit.x + 1e-12, "pan x stays in its limit")
    expect(abs(fill.pan.y) <= limit.y + 1e-12, "pan y stays in its limit")
    // Out and back in: the floor holds both ways and the base never toggles.
    for _ in 0..<20 {
      spacing *= 1.2
      expect(fill.sample(spacing: spacing, mid: mid), "spreading applies")
    }
    expect(fill.zoom > cover, "spreading leaves the floor")
    for _ in 0..<60 {
      spacing *= 0.85
      expect(fill.sample(spacing: spacing, mid: mid), "pulling back applies")
    }
    expectClose(fill.zoom, cover, 0, "the floor holds on the way back")
    expect(fill.base == .fill, "the gesture never toggles the base")
  }

  private static func aFillStrokeSanitizesAStaleFitZoomUpToTheCover() {
    // A Fill base with a stale fit zoom (a base change the stroke predates
    // cannot happen through the view, but a direct start still floors): the
    // first sample clamps up to the cover instead of reporting fit.
    let fill = stroke(.fill, startZoom: MirrorGeometry.minZoom)
    expect(fill.sample(spacing: 100, mid: mid), "the first sample applies")
    expectClose(fill.zoom, cover, 0, "the first sample clamps up to the cover")
    expect(fill.base == .fill, "the stroke stays Fill")
  }

  // MARK: - A Fit stroke crosses the cover and keeps the Fit base

  private static func aFitStrokeCrossingTheCoverKeepsItsBase() {
    let fit = stroke(.fit, startZoom: MirrorGeometry.minZoom)
    expect(fit.base == .fit, "a Fit stroke freezes Fit")
    expectClose(fit.floor, MirrorGeometry.minZoom, 0, "a Fit stroke floors at 1")
    // Spread out: the zoom crosses the cover while the base stays Fit.
    var spacing = 100.0
    var crossed = false
    for _ in 0..<60 {
      spacing *= 1.1
      expect(fit.sample(spacing: spacing, mid: mid), "the spread applies")
      if fit.zoom >= cover { crossed = true }
    }
    expect(crossed, "the sequence must cross the cover")
    expect(fit.zoom > cover, "the Fit stroke passed the cover")
    expect(fit.base == .fit, "passing the cover changes no base")
    // And back to the landing spacing: Fit is the way back, exactly.
    for _ in 0..<60 {
      spacing /= 1.1
      expect(fit.sample(spacing: spacing, mid: mid), "the pull back applies")
    }
    expectClose(fit.zoom, MirrorGeometry.minZoom, 1e-9, "Fit is the way back")
    expectClose(fit.pan.x, 0, 1e-9, "the pan x returns")
    expectClose(fit.pan.y, 0, 1e-9, "the pan y returns")
    expect(fit.base == .fit, "the base is still Fit")
  }

  // MARK: - The settle keeps the low band only

  private static func theSettleRestsAtTheBaseInsideTheLowBandAndStaysOtherwise() {
    // The low band is the kept snap: within 2% of the base it rests there.
    expectClose(MirrorGeometry.settleStroke(1.0, base: 1.0), 1.0, 0, "fit rests at fit")
    expectClose(MirrorGeometry.settleStroke(1.019, base: 1.0), 1.0, 0, "the low band rests at fit")
    expectClose(
      MirrorGeometry.settleStroke(cover * 1.001, base: cover), cover, 0,
      "the low band rests at the Fill cover")
    // Above the band it stays, even on the cover: the absolute cover snap is
    // retired from the gesture path, passing through it changes no mode.
    expectClose(MirrorGeometry.settleStroke(1.5, base: 1.0), 1.5, 1e-12, "above the band stays")
    expectClose(
      MirrorGeometry.settleStroke(cover * 1.01, base: 1.0), cover * 1.01, 1e-12,
      "crossing the cover from Fit stays")
    expectClose(
      MirrorGeometry.settleStroke(cover * 1.5, base: cover), cover * 1.5, 1e-12,
      "above the band on Fill stays")
    // Settles never move against the fingers and never leave the range: above
    // the base the drawing only shrinks to it, below the base it floors up.
    for zoom in [1.0, 1.019, 1.5, cover, cover * 1.01, cover * 1.5, ceiling] {
      for base in [1.0, cover] {
        let settled = MirrorGeometry.settleStroke(zoom, base: base)
        if zoom >= base {
          expect(settled <= zoom + 1e-12, "settle grew \(zoom) -> \(settled)")
        } else {
          expectClose(settled, base, 0, "settle must floor \(zoom) to \(base)")
        }
        expect(settled >= base - 1e-12 && settled <= ceiling + 1e-12, "settle stays in range")
      }
    }
    // Degenerate inputs read as the base, never as fit-plus-cover together.
    expectClose(MirrorGeometry.settleStroke(.nan, base: cover), cover, 0, "NaN rests at the base")
    expectClose(
      MirrorGeometry.settleStroke(0.5, base: .nan), MirrorGeometry.minZoom, 0,
      "a NaN base reads as fit")
  }

  // MARK: - Matching shapes collapse Fill onto Fit

  private static func matchingShapesCollapseTheFillFloorOntoFit() {
    // Same shape as the pane: the cover is 1, so a Fill stroke floors where a
    // Fit one does. No mode can report fit and cover apart from the tie.
    let fill = stroke(.fill, startZoom: 1.0, picture: square)
    expectClose(MirrorGeometry.coverZoom(pane: pane, picture: square), 1.0, 0, "same shape covers at 1")
    expectClose(fill.floor, 1.0, 0, "the Fill floor collapses onto Fit")
    expect(fill.sample(spacing: 40, mid: mid), "the sample applies")
    expectClose(fill.zoom, MirrorGeometry.minZoom, 0, "the tie reads zoom 1")
    expect(fill.base == .fill, "the base is still Fill at the tie")
  }

  // MARK: - The switch moves the base; the next stroke picks it up

  private static func consecutiveStrokesFreezeWhateverBaseTheSwitchLeft() {
    // A pinch from Fit ends; the switch moves to Fill; the next stroke starts
    // at the cover and floors there. Strokes never share a base.
    let first = stroke(.fit, startZoom: MirrorGeometry.minZoom)
    expect(first.sample(spacing: 200, mid: mid), "the Fit stroke applies")
    expect(first.zoom > 1.0, "the Fit stroke zoomed")
    let second = stroke(.fill, startZoom: cover)
    expect(second.sample(spacing: 50, mid: mid), "the Fill stroke applies")
    expectClose(second.zoom, cover, 0, "the Fill stroke floors at the cover")
    expect(first.base == .fit, "the first stroke keeps its base")
    expect(second.base == .fill, "the second stroke freezes the switch's base")
  }

  // MARK: - The base floor is the mode

  private static func theBaseFloorIsTheMode() {
    expectClose(MirrorBaseScale.fit.floor(pane: pane, picture: wide), 1, 0, "Fit floors at 1")
    expectClose(
      MirrorBaseScale.fill.floor(pane: pane, picture: wide), cover, 0, "Fill floors at the cover")
    expectClose(
      MirrorBaseScale.fill.floor(pane: pane, picture: nil), 1, 0, "no picture floors at 1")
    expectClose(
      MirrorBaseScale.fill.floor(pane: .zero, picture: wide), 1, 0,
      "an undrawable pane floors at 1")
  }

  // MARK: - Off-centre focal points with a real pan

  private static func offCentreFocalPointsKeepTheAnchor() {
    // Both bases start well above their floor so both pan limits are
    // positive: an off-centre midpoint with a non-zero pan can actually hold.
    // A centre focal with zero pan would pass for any ratio.
    let cases: [(base: MirrorBaseScale, picture: MirrorGeometry.Size, zoom: Double, pan: MirrorGeometry.Point)] = [
      (.fit, square, 2, MirrorGeometry.Point(x: 30, y: -40)),
      (.fill, wide, cover * 2, MirrorGeometry.Point(x: 120, y: 60)),
    ]
    for test in cases {
      let start = MirrorGeometry.Point(x: 120, y: 260)
      let stroke = MirrorPinchStroke(
        pane: pane, picture: test.picture,
        ceiling: MirrorGeometry.maxZoom(
          coverZoom: MirrorGeometry.coverZoom(pane: pane, picture: test.picture)),
        startZoom: test.zoom, startPan: test.pan, spacing: 80, mid: start, base: test.base)
      var spacing = 80.0
      var from = start
      var anchoredSamples = 0
      for index in 0..<30 {
        spacing *= index % 2 == 0 ? 1.06 : 0.94
        let to = MirrorGeometry.Point(
          x: min(max(from.x + (index % 2 == 0 ? 18 : -12), 0), pane.width),
          y: min(max(from.y + (index % 3 == 0 ? 14 : -9), 0), pane.height))
        let beforeZoom = stroke.zoom
        let beforePan = stroke.pan
        expect(stroke.sample(spacing: spacing, mid: to), "the off-centre sample applies")
        expect(stroke.base == test.base, "the gesture never toggles the base")
        let fitted = MirrorGeometry.fittedSize(pane: pane, picture: test.picture)
        let limit = MirrorGeometry.panLimits(pane: pane, fitted: fitted, zoom: stroke.zoom)
        guard abs(stroke.pan.x) < limit.x - 1e-9, abs(stroke.pan.y) < limit.y - 1e-9,
          let fraction = MirrorGeometry.frameFraction(
            point: from, pane: pane, picture: test.picture, zoom: beforeZoom, pan: beforePan)
        else {
          from = to
          continue
        }
        anchoredSamples += 1
        let drawnWidth = fitted.width * stroke.zoom
        let drawnHeight = fitted.height * stroke.zoom
        let left = pane.width / 2 - drawnWidth / 2 + stroke.pan.x
        let top = pane.height / 2 - drawnHeight / 2 + stroke.pan.y
        expectClose(left + fraction.x * drawnWidth, to.x, 1e-6, "off-centre anchor x")
        expectClose(top + fraction.y * drawnHeight, to.y, 1e-6, "off-centre anchor y")
        from = to
      }
      expect(anchoredSamples > 10, "most \(test.base) samples compare unclamped")
    }
  }

  // MARK: - The floor clamps before the anchor math

  private static func theFloorClampsBeforeTheAnchorMath() {
    // At the Fill floor, pulling in must compute the pan with ratio 1: the old
    // order clamped the zoom afterwards and committed the pan of the rejected
    // zoom. The midpoint moves, so the pan is not trivially zero.
    let from = MirrorGeometry.Point(x: 140, y: 300)
    let to = MirrorGeometry.Point(x: 175, y: 340)
    let startPan = MirrorGeometry.Point(x: 100, y: 0)
    let stroke = MirrorPinchStroke(
      pane: pane, picture: wide, ceiling: ceiling,
      startZoom: cover, startPan: startPan, spacing: 120, mid: from, base: .fill)
    expect(stroke.sample(spacing: 100, mid: to), "the pull-in applies")
    expectClose(stroke.zoom, cover, 0, "the sample stays on the floor")
    let accepted = anchored(zoom: cover, pan: startPan, next: cover, from: from, to: to)
    expectClose(stroke.pan.x, accepted.pan.x, 1e-12, "the pan is anchored at ratio 1 x")
    expectClose(stroke.pan.y, accepted.pan.y, 1e-12, "the pan is anchored at ratio 1 y")
    expect(abs(accepted.pan.x - startPan.x) > 1e-3, "the moved midpoint moves the pan")
    // The rejected ratio would have put the pan elsewhere: the case has teeth.
    let rejected = anchored(
      zoom: cover, pan: startPan, next: cover * (100.0 / 120.0), from: from, to: to)
    expect(abs(rejected.pan.x - stroke.pan.x) > 1e-6, "the rejected ratio is not committed")
  }

  // MARK: - A stale start below the floor

  private static func aStaleStartBelowTheFloorClampsUp() {
    // Unreachable from the view (a stroke freezes the base the view already
    // floored at), but the stroke contract matches Android's minScale: a
    // direct start below the floor clamps on the first sample.
    let from = MirrorGeometry.Point(x: 150, y: 300)
    let to = MirrorGeometry.Point(x: 260, y: 420)
    let startPan = MirrorGeometry.Point(x: 30, y: -20)
    let stale = MirrorPinchStroke(
      pane: pane, picture: wide, ceiling: ceiling,
      startZoom: MirrorGeometry.minZoom, startPan: startPan,
      spacing: 100, mid: from, base: .fill)
    expect(stale.sample(spacing: 100, mid: to), "the first sample applies")
    expectClose(stale.zoom, cover, 0, "the first sample clamps up to the cover")
    let expected = anchored(
      zoom: MirrorGeometry.minZoom, pan: startPan, next: cover, from: from, to: to)
    expectClose(stale.pan.x, expected.pan.x, 1e-12, "the pan is anchored at the accepted scale x")
    expectClose(stale.pan.y, expected.pan.y, 1e-12, "the pan is anchored at the accepted scale y")
    expect(stale.pan.x > 0, "the stale pan is not silently centred")
    expect(stale.base == .fill, "the base stays Fill")
  }

  // MARK: - The view's contract (source audit)

  // The view is a UIKit/ExpoModulesCore subclass and cannot be instantiated by
  // an offline swiftc probe. The pure helpers above carry the values; the
  // audits below only pin that the view delegates to them.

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

  private static func theViewFreezesItsBaseIntoEveryStroke() {
    let start = memberBody(source("ios/AppShareMirrorView.swift"), "private func startPinch()")
    expect(
      start.contains("base: base"),
      "startPinch must freeze the view's base into the stroke, or a Fill pinch would floor at fit")
  }

  private static func theViewSettlesTheGestureFactorAgainstTheBase() {
    let end = memberBody(source("ios/AppShareMirrorView.swift"), "private func endStroke()")
    expect(
      end.contains("settleStroke("),
      "endStroke must settle against the frozen base, or a Fill pinch could come back reporting fit")
    expect(
      !end.contains("settleZoom("),
      "the absolute cover snap is retired from the gesture path")
  }

  private static func theViewFloorsCommandsAndResizesAtTheBase() {
    // Values first: a Fill drawing under the NEW cover resolves at it.
    let oldPane = MirrorGeometry.Size(width: 400, height: 800)
    let newPane = MirrorGeometry.Size(width: 200, height: 800)
    let oldCover = MirrorGeometry.coverZoom(pane: oldPane, picture: wide)
    let newCover = MirrorGeometry.coverZoom(pane: newPane, picture: wide)
    expectClose(oldCover, 3.2, 1e-12, "the old pane covers at 3.2")
    expectClose(newCover, 6.4, 1e-12, "the new pane covers at 6.4")
    let under = 4.8
    let resolved = MirrorBaseScale.fill.resolvedGeometry(
      zoom: under, pan: MirrorGeometry.Point(x: 10_000, y: 0),
      pane: newPane, picture: wide, oldCover: oldCover, oldPane: oldPane)
    expectClose(resolved.zoom, newCover, 0, "a Fill zoom under the new cover resolves at it")
    let fitted = MirrorGeometry.fittedSize(pane: newPane, picture: wide)
    let limits = MirrorGeometry.panLimits(pane: newPane, fitted: fitted, zoom: newCover)
    expect(abs(resolved.pan.x) <= limits.x + 1e-12, "the pan is held to the new limits")
    expect(abs(resolved.pan.x) < 10_000, "the stale pan is not kept")
    // The same zoom on a Fit base keeps its value: the floor is the base.
    let fit = MirrorBaseScale.fit.resolvedGeometry(
      zoom: under, pan: .zero,
      pane: newPane, picture: wide, oldCover: oldCover, oldPane: oldPane)
    expectClose(fit.zoom, under, 0, "a Fit drawing keeps its zoom")
    // A stale fit zoom on Fill resolves at the cover too.
    let stale = MirrorBaseScale.fill.resolvedGeometry(
      zoom: MirrorGeometry.minZoom, pan: .zero,
      pane: newPane, picture: wide, oldCover: oldCover, oldPane: oldPane)
    expectClose(stale.zoom, newCover, 0, "a stale fit zoom resolves at the new cover")
    expect(stale.pan.x == 0 && stale.pan.y == 0, "the stale fit pan stays centred")
    // Above the new cover the value stays.
    let above = MirrorBaseScale.fill.resolvedGeometry(
      zoom: newCover * 1.5, pan: .zero,
      pane: newPane, picture: wide, oldCover: oldCover, oldPane: oldPane)
    expectClose(above.zoom, newCover * 1.5, 1e-12, "a Fill zoom above the cover stays")
    // The sitting cover retargets, and the pan scales with the pane.
    let retarget = MirrorBaseScale.fill.resolvedGeometry(
      zoom: oldCover, pan: .zero,
      pane: newPane, picture: wide, oldCover: oldCover, oldPane: oldPane)
    expectClose(retarget.zoom, newCover, 0, "a sitting cover retargets")
    let scaled = MirrorBaseScale.fit.resolvedGeometry(
      zoom: 10, pan: MirrorGeometry.Point(x: 100, y: 50),
      pane: newPane, picture: wide, oldCover: oldCover, oldPane: oldPane)
    expectClose(scaled.pan.x, 50, 1e-12, "the pan scales with the pane x")
    expectClose(scaled.pan.y, 50, 1e-12, "the pan scales with the pane y")
    // The view delegates to the resolver and floors commands at the base.
    let view = source("ios/AppShareMirrorView.swift")
    expect(
      memberBody(view, "func setZoom(").contains("baseFloor"),
      "setZoom must floor at the base, or a command from Fill would go under the cover")
    expect(
      memberBody(view, "private func resolveGeometry(").contains("base.resolvedGeometry("),
      "a resize must resolve through the base, or a fold would leave Fill under the cover")
  }

  private static func theViewMovesTheBaseOnlyThroughTheSwitchAndNewShares() {
    // Values first: each command's base and zoom on a drawable picture.
    let fit = MirrorBaseCommand.fit.applied(pane: pane, picture: wide)
    expect(fit.base == .fit, "fit() selects Fit")
    expectClose(fit.zoom, MirrorGeometry.minZoom, 0, "fit() draws at zoom 1")
    let fill = MirrorBaseCommand.fill.applied(pane: pane, picture: wide)
    expect(fill.base == .fill, "fill() selects Fill")
    expectClose(fill.zoom, cover, 0, "fill() draws at the cover")
    // A window share ignores startAt; a screen share reads it.
    for startAt in ["fit", "cover"] {
      let window = MirrorBaseCommand.firstFrame(isWindowShare: true, startAt: startAt)
        .applied(pane: pane, picture: wide)
      expect(window.base == .fit, "a window share starts at Fit for startAt \(startAt)")
      expectClose(window.zoom, MirrorGeometry.minZoom, 0, "a window share starts at zoom 1")
    }
    for startAt in ["fit", "cover"] {
      let screen = MirrorBaseCommand.firstFrame(isWindowShare: false, startAt: startAt)
        .applied(pane: pane, picture: wide)
      expect(
        screen.base == (startAt == "fit" ? MirrorBaseScale.fit : .fill),
        "a screen share follows \(startAt)")
      expectClose(
        screen.zoom, startAt == "fit" ? MirrorGeometry.minZoom : cover, 0,
        "a screen share starts at the \(startAt) zoom")
    }
    // The view runs exactly these commands at the three move sites.
    let view = source("ios/AppShareMirrorView.swift")
    expect(
      memberBody(view, "func fit(").contains("MirrorBaseCommand.fit"),
      "fit() must run the switch command")
    expect(
      memberBody(view, "func fill(").contains("MirrorBaseCommand.fill"),
      "fill() must run the switch command")
    expect(
      memberBody(view, "private func applyFirstFrame(").contains("MirrorBaseCommand.firstFrame"),
      "a first frame must run the share-start command")
  }

  private static func theViewReportsTheModeNotAnEqualityOfNumbers() {
    let viewport = memberBody(source("ios/AppShareMirrorView.swift"), "func currentViewport()")
    expect(
      viewport.contains("\"isCover\": base == MirrorBaseScale.fill"),
      "isCover must read the base: a Fit pinch past the cover still reads Fit")
  }

  /// Fill draws through the cover rule and the surface follows the pane: a
  /// Fill rect is never applied to a stale, differently sized drawing area.
  private static func theViewDrawsFillThroughTheCoverRule() {
    let view = source("ios/AppShareMirrorView.swift")
    expect(
      memberBody(view, "private func pictureDrawing(")
        .contains("cover: base == MirrorBaseScale.fill"),
      "pictureDrawing must hold a Fill rect to the pane (aspect-fill)")
    expect(
      memberBody(view, "func syncLivePictureGeometry()").contains("liveSurface.frame = bounds"),
      "the surface must follow the pane exactly, or the rect lands in a stale surface")
    let surface = source("ios/MirrorPictureSurface.swift")
    expect(
      memberBody(surface, "override func layoutSubviews()")
        .contains("intendedHost?.syncLivePictureGeometry()"),
      "the surface must re-derive the picture rect after its own bounds change")
  }
}
