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
// - consecutive strokes freeze whatever base the switch left.
//
// The view is a UIKit/ExpoModulesCore subclass and cannot be instantiated by
// an offline swiftc probe, so the view half is covered the way
// MirrorPinchTransformProbe does it: the real pure stroke and settle above,
// plus audits of the exact view functions that freeze the base, floor commands
// and resizes, and report the mode.

@main
private struct MirrorBaseScaleProbe {
  private static let pane = MirrorGeometry.Size(width: 400, height: 800)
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
    theViewFreezesItsBaseIntoEveryStroke()
    theViewSettlesTheGestureFactorAgainstTheBase()
    theViewFloorsCommandsAndResizesAtTheBase()
    theViewMovesTheBaseOnlyThroughTheSwitchAndNewShares()
    theViewReportsTheModeNotAnEqualityOfNumbers()
    theViewDrawsFillThroughTheCoverRule()
    theViewCancelsTheStrokeOnAPaneChange()
    theViewKeepsTheSessionOnAPaneChange()
    theViewRebasesTheStrokeRollback()
    print(
      "PASS mirror base scale: Fill floors at cover, Fit crossing keeps Fit, "
        + "factor settle, re-derive, degenerate, cover rect")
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
    picture: MirrorGeometry.Size? = nil,
    view: MirrorGeometry.Size? = nil
  ) -> MirrorPinchStroke {
    let view = view ?? pane
    let picture = picture ?? wide
    return MirrorPinchStroke(
      pane: view, picture: picture,
      ceiling: MirrorGeometry.maxZoom(
        coverZoom: MirrorGeometry.coverZoom(pane: view, picture: picture)),
      startZoom: startZoom, startPan: .zero, spacing: spacing, mid: at ?? mid, base: base)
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
    let same = MirrorGeometry.Size(width: 400, height: 800)
    let fill = stroke(.fill, startZoom: 1.0, picture: same)
    expectClose(MirrorGeometry.coverZoom(pane: pane, picture: same), 1.0, 0, "same shape covers at 1")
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

  // MARK: - The view's contract (source audit)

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
    let view = source("ios/AppShareMirrorView.swift")
    expect(
      memberBody(view, "func setZoom(").contains("baseFloor"),
      "setZoom must floor at the base, or a command from Fill would go under the cover")
    expect(
      memberBody(view, "private func resolveGeometry(").contains("MirrorBaseScale.fill"),
      "a resize must re-derive a Fill drawing at the new cover, or a fold would leave it under it")
  }

  private static func theViewMovesTheBaseOnlyThroughTheSwitchAndNewShares() {
    let view = source("ios/AppShareMirrorView.swift")
    expect(
      memberBody(view, "func fit(").contains("MirrorBaseScale.fit"),
      "fit() moves the base to Fit")
    expect(
      memberBody(view, "func fill(").contains("MirrorBaseScale.fill"),
      "fill() moves the base to Fill")
    expect(
      memberBody(view, "private func applyFirstFrame(").contains("MirrorBaseScale.fill"),
      "a cover start moves the base to Fill")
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

  /// A layout or keyboard resize invalidates an in-flight stroke: its cached
  /// fractions belong to the old drawing, so the pane change cancels it.
  private static func theViewCancelsTheStrokeOnAPaneChange() {
    let layout = memberBody(
      source("ios/AppShareMirrorView.swift"), "override func layoutSubviews()")
    expect(
      layout.contains("pane != previous") && layout.contains("cancelLiveStroke()"),
      "layoutSubviews must cancel the stroke exactly when the pane changed")
  }

  /// A fold keeps the session and its selected display: the new pane is
  /// published on the same share, never a new one.
  private static func theViewKeepsTheSessionOnAPaneChange() {
    let sync = memberBody(source("ios/AppShareMirrorView.swift"), "private func syncPane(")
    expect(
      sync.contains("session.paneDidChange("),
      "a fold keeps the session and publishes the new pane")
    for forbidden in ["shareScreen(", "stopSharing(", "disconnect(", "clearPicture("] {
      expect(!sync.contains(forbidden), "a fold must not \(forbidden)")
    }
  }

  /// The §5.5 rebase keeps an active stroke's rollback inside the new pane.
  private static func theViewRebasesTheStrokeRollback() {
    let rebase = memberBody(
      source("ios/AppShareMirrorView.swift"), "private func updateViewportGeometry(")
    expect(
      rebase.contains("strokeStart.zoom") && rebase.contains("strokeStart.pan"),
      "a fold must rebase the stroke rollback too, or cancel restores the old pan")
  }
}
