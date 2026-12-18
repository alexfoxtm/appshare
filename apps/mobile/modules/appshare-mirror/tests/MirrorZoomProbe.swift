import Foundation

// Offline probe for the animated zoom commands (MirrorZoomAnimation):
//   swiftc apps/mobile/modules/appshare-mirror/ios/MirrorGeometry.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorZoomAnimation.swift \
//     apps/mobile/modules/appshare-mirror/tests/MirrorZoomProbe.swift \
//     -o /tmp/MirrorZoomProbe && /tmp/MirrorZoomProbe
//
// The animation is the real production type the view drives from its display
// link. Every frame is checked as a pinch step whose midpoint never moved, so
// the picture point under the anchor stays put, and the run is checked to be
// short (under 300 ms) with at least four 60 Hz frames and an exact landing.
//
// The view is a UIKit/ExpoModulesCore subclass and cannot be instantiated by
// an offline swiftc probe, so its wiring (display link, cancellation on a
// command or a touch) is audited in the source.

@main
private struct MirrorZoomProbe {
  private static let pane = MirrorGeometry.Size(width: 400, height: 300)
  private static let picture = MirrorGeometry.Size(width: 1440, height: 900)
  private static let anchor = MirrorGeometry.Point(x: 120, y: 120)
  private static let frameMs: Int64 = 1000 / 60

  static func main() {
    framesStayShortAndEndOnTheTarget()
    theAnchorStaysPutThroughTheRun()
    aZoomOutKeepsTheAnchor()
    aFitToFillRunDrawsTheGrowingRectangle()
    aCancelledFillMapsTheTouchThroughTheDrawnRect()
    oneStepCommandsPlanNoFrames()
    aBaseChangeAppliesInOneStep()
    theViewCancelsOnACommandOrTouch()
    aResizeLandsOnTheCommandTarget()
    print(
      "PASS mirror zoom animation: under 300 ms, at least four 60 Hz frames, "
        + "exact target, anchor held both ways, Fill drawn frame by frame, "
        + "one step when motion is off, cancelled by a command or touch, "
        + "landed on target by a resize, a base change applied whole")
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

  // MARK: - Geometry

  private static func fitted() -> MirrorGeometry.Size {
    MirrorGeometry.fittedSize(pane: pane, picture: picture)
  }

  private static func ceiling() -> Double {
    MirrorGeometry.maxZoom(coverZoom: MirrorGeometry.coverZoom(pane: pane, picture: picture))
  }

  private static func animation(
    from start: MirrorZoomAnimation.Frame, to target: MirrorZoomAnimation.Frame
  ) -> MirrorZoomAnimation {
    MirrorZoomAnimation(
      start: start, target: target, anchor: anchor, pane: pane, fitted: fitted(),
      ceiling: ceiling())
  }

  /// The target a command resolves: one pinch step with the midpoint fixed.
  private static func resolved(
    zoom: Double, from start: MirrorZoomAnimation.Frame
  ) -> MirrorZoomAnimation.Frame {
    let step = MirrorGeometry.pinchStep(
      zoom: start.zoom, pan: start.pan, pane: pane, fitted: fitted(), maxZoom: ceiling(),
      from: anchor, to: anchor, factor: zoom / start.zoom)
    return MirrorZoomAnimation.Frame(zoom: step.zoom, pan: step.pan)
  }

  /// What the view asks before it schedules a run: nil means apply once.
  private static func plan(
    animated: Bool = true, reduceMotion: Bool = false,
    from start: MirrorZoomAnimation.Frame, to target: MirrorZoomAnimation.Frame
  ) -> MirrorZoomAnimation? {
    MirrorZoomAnimation.plan(
      animated: animated, reduceMotion: reduceMotion, start: start, target: target,
      anchor: anchor, pane: pane, fitted: fitted(), ceiling: ceiling())
  }

  private static func panePointOf(
    _ fraction: MirrorGeometry.Point, zoom: Double, pan: MirrorGeometry.Point
  ) -> MirrorGeometry.Point {
    let fitted = fitted()
    let drawnWidth = fitted.width * zoom
    let drawnHeight = fitted.height * zoom
    let left = pane.width / 2 - drawnWidth / 2 + pan.x
    let top = pane.height / 2 - drawnHeight / 2 + pan.y
    return MirrorGeometry.Point(
      x: left + fraction.x * drawnWidth, y: top + fraction.y * drawnHeight)
  }

  /// At a limit the anchor cannot hold: the picture edge is already at the pane edge.
  private static func holdsAnchor(zoom: Double, pan: MirrorGeometry.Point) -> Bool {
    guard zoom > MirrorGeometry.minZoom + 1e-9, zoom < ceiling() - 1e-9 else { return false }
    let limit = MirrorGeometry.panLimits(pane: pane, fitted: fitted(), zoom: zoom)
    return abs(pan.x) < limit.x - 1e-9 && abs(pan.y) < limit.y - 1e-9
  }

  // MARK: - Frames

  private static func framesStayShortAndEndOnTheTarget() {
    expect(MirrorZoomAnimation.durationMs < 300, "a command must finish in under 300 ms")
    let start = MirrorZoomAnimation.Frame(zoom: 1, pan: .zero)
    let target = resolved(zoom: 3, from: start)
    let animation = animation(from: start, to: target)
    expect(animation.frame(at: 0) == start, "the first frame is the state the command found")
    var frames = 0
    var elapsed: Int64 = 0
    var previous = animation.frame(at: 0)
    while !animation.isFinished(at: elapsed) {
      elapsed += frameMs
      let frame = animation.frame(at: elapsed)
      if !animation.isFinished(at: elapsed) {
        frames += 1
        expect(frame.zoom > previous.zoom, "every frame moves toward the target")
      }
      previous = frame
    }
    expect(frames >= 4, "at least four 60 Hz frames before the target, got \(frames)")
    expect(previous == target, "the last frame is the target exactly")
    expect(
      animation.frame(at: MirrorZoomAnimation.durationMs) == target,
      "the duration ends on the target")
    expect(animation.frame(at: 10_000) == target, "a late frame stays on the target")
  }

  private static func theAnchorStaysPutThroughTheRun() {
    let start = MirrorZoomAnimation.Frame(zoom: 1, pan: .zero)
    let target = resolved(zoom: 3, from: start)
    let animation = animation(from: start, to: target)
    guard
      let fraction = MirrorGeometry.frameFraction(
        point: anchor, pane: pane, picture: picture, zoom: start.zoom, pan: start.pan)
    else { preconditionFailure("the anchor is not in the picture") }
    var checked = 0
    var elapsed: Int64 = frameMs
    while !animation.isFinished(at: elapsed) {
      let frame = animation.frame(at: elapsed)
      if holdsAnchor(zoom: frame.zoom, pan: frame.pan) {
        let under = panePointOf(fraction, zoom: frame.zoom, pan: frame.pan)
        expectClose(under.x, anchor.x, 1e-6, "anchor x at \(elapsed) ms")
        expectClose(under.y, anchor.y, 1e-6, "anchor y at \(elapsed) ms")
        checked += 1
      }
      elapsed += frameMs
    }
    expect(checked >= 4, "the anchor held on at least four frames, got \(checked)")
  }

  private static func aZoomOutKeepsTheAnchor() {
    let start = MirrorZoomAnimation.Frame(zoom: 4, pan: .zero)
    let target = resolved(zoom: 1.5, from: start)
    let animation = animation(from: start, to: target)
    guard
      let fraction = MirrorGeometry.frameFraction(
        point: anchor, pane: pane, picture: picture, zoom: start.zoom, pan: start.pan)
    else { preconditionFailure("the anchor is not in the picture") }
    var checked = 0
    var elapsed: Int64 = frameMs
    while !animation.isFinished(at: elapsed) {
      let frame = animation.frame(at: elapsed)
      if holdsAnchor(zoom: frame.zoom, pan: frame.pan) {
        let under = panePointOf(fraction, zoom: frame.zoom, pan: frame.pan)
        expectClose(under.x, anchor.x, 1e-6, "zoom-out anchor x at \(elapsed) ms")
        expectClose(under.y, anchor.y, 1e-6, "zoom-out anchor y at \(elapsed) ms")
        checked += 1
      }
      elapsed += frameMs
    }
    expect(checked >= 4, "the anchor held while zooming out, got \(checked) frames")
    expect(
      animation.frame(at: MirrorZoomAnimation.durationMs) == target,
      "a zoom-out lands on its target too")
  }

  // MARK: - The drawn rectangle

  /// The rectangle the view draws on this frame for a Fill base: the same
  /// `pictureRect(..., cover: true)` call `pictureDrawing` makes when
  /// `base == .fill`. Fill holds the rectangle to the pane only once the zoom
  /// reaches the cover.
  private static func drawnRect(_ frame: MirrorZoomAnimation.Frame) -> MirrorGeometry.Rect {
    MirrorGeometry.pictureRect(
      pane: pane, fitted: fitted(), zoom: frame.zoom, pan: frame.pan, cover: true)
  }

  /// Fit to Fill is the app's Fill action. The stored zoom can travel smoothly
  /// while the drawn rectangle jumps straight to the cover; this walks the run
  /// and checks the rectangle itself grows with the zoom and only covers at
  /// the end.
  private static func aFitToFillRunDrawsTheGrowingRectangle() {
    let cover = MirrorGeometry.coverZoom(pane: pane, picture: picture)
    let start = MirrorZoomAnimation.Frame(zoom: MirrorGeometry.minZoom, pan: .zero)
    let target = resolved(zoom: cover, from: start)
    let animation = animation(from: start, to: target)
    let coverWidth = fitted().width * cover

    let first = drawnRect(animation.frame(at: 0))
    expectClose(first.width, fitted().width, 1e-9, "the first frame draws the Fit width")
    expect(first.width < coverWidth - 1e-9, "the first frame is not already the cover")

    var elapsed: Int64 = 0
    var previous = first.width
    var growing = 1
    var inBetween = 0
    while true {
      let frame = animation.frame(at: elapsed)
      if animation.isFinished(at: elapsed) { break }
      let rect = drawnRect(frame)
      expect(
        !MirrorGeometry.covers(zoom: frame.zoom, pane: pane, fitted: fitted()),
        "an in-between Fill frame does not cover yet (\(elapsed) ms)")
      expect(rect.width < coverWidth - 1e-9, "the drawn width is not the cover at \(elapsed) ms")
      expectClose(rect.width, fitted().width * frame.zoom, 1e-9, "the drawn width follows the zoom")
      if elapsed > 0 {
        expect(rect.width > previous, "the drawn rectangle grows at \(elapsed) ms")
        growing += 1
      }
      previous = rect.width
      inBetween += 1
      elapsed += frameMs
    }
    expect(inBetween >= 4, "at least four in-between frames, got \(inBetween)")
    expect(growing >= 4, "the rectangle grows across at least four frames, got \(growing)")

    let last = drawnRect(animation.frame(at: MirrorZoomAnimation.durationMs))
    expect(
      animation.frame(at: MirrorZoomAnimation.durationMs) == target,
      "the Fill lands on its target")
    expect(
      MirrorGeometry.covers(zoom: target.zoom, pane: pane, fitted: fitted()),
      "a finished Fill is at the cover")
    expectClose(last.width, coverWidth, 1e-9, "the finished Fill draws the cover width")
  }

  /// A touch cancels a running Fill where it is: the drawing keeps the frame's
  /// rectangle and input maps through the same zoom and pan. A fraction taken
  /// on the drawn rectangle must come back unchanged, and the cover drawing
  /// the old code showed would not have matched that touch.
  private static func aCancelledFillMapsTheTouchThroughTheDrawnRect() {
    let cover = MirrorGeometry.coverZoom(pane: pane, picture: picture)
    let start = MirrorZoomAnimation.Frame(zoom: MirrorGeometry.minZoom, pan: .zero)
    let target = resolved(zoom: cover, from: start)
    let animation = animation(from: start, to: target)
    // The touch lands 16 ms in, before the run reaches the cover.
    let frame = animation.frame(at: frameMs)
    let rect = drawnRect(frame)
    expect(
      !MirrorGeometry.covers(zoom: frame.zoom, pane: pane, fitted: fitted()),
      "the cancelled Fill is below the cover")
    let fraction = MirrorGeometry.Point(x: 0.95, y: 0.5)
    let touch = MirrorGeometry.Point(
      x: rect.x + fraction.x * rect.width, y: rect.y + fraction.y * rect.height)
    guard
      let mapped = MirrorGeometry.frameFraction(
        point: touch, pane: pane, picture: picture, zoom: frame.zoom, pan: frame.pan)
    else { preconditionFailure("the touch must map") }
    expectClose(mapped.x, fraction.x, 1e-9, "the cancelled Fill maps the drawn x")
    expectClose(mapped.y, fraction.y, 1e-9, "the cancelled Fill maps the drawn y")
    // The same touch against the cover rectangle the old drawing showed.
    let coverRect = MirrorGeometry.pictureRect(
      pane: pane, fitted: fitted(), zoom: cover, pan: frame.pan, cover: true)
    let shown = MirrorGeometry.Point(
      x: (touch.x - coverRect.x) / coverRect.width,
      y: (touch.y - coverRect.y) / coverRect.height)
    expect(
      abs(shown.x - fraction.x) > 0.05,
      "the old cover drawing disagreed with the touch: \(shown.x) vs \(fraction.x)")
  }

  // MARK: - One step instead of frames

  /// A command that must not animate applies its target once: an explicit
  /// false, Reduce Motion, or a target the drawing already has. Nothing is
  /// scheduled, and the one step is exactly the run's last frame.
  private static func oneStepCommandsPlanNoFrames() {
    let start = MirrorZoomAnimation.Frame(zoom: 1, pan: .zero)
    let target = resolved(zoom: 3, from: start)
    expect(plan(animated: false, from: start, to: target) == nil, "animated false applies once")
    expect(
      plan(animated: true, reduceMotion: true, from: start, to: target) == nil,
      "Reduce Motion applies once")
    expect(plan(from: target, to: target) == nil, "a command already at its target applies once")
    let animation = plan(from: start, to: target)
    expect(animation != nil, "motion allowed and a real change plans frames")
    expect(
      animation?.frame(at: MirrorZoomAnimation.durationMs) == target,
      "the planned run ends on the one-step target")
  }

  // MARK: - The view wiring (source audit)

  /// Leaving Fill for Fit is a mode change: it applies whole, so the resize the
  /// switch causes can never strand the drawing between the bases (Fit at 1.4x).
  private static func aBaseChangeAppliesInOneStep() {
    expect(
      !MirrorZoomAnimation.animates(animated: true, baseChanged: true),
      "a base change must apply in one step")
    expect(
      MirrorZoomAnimation.animates(animated: true, baseChanged: false),
      "a same-base command still animates")
    expect(
      !MirrorZoomAnimation.animates(animated: false, baseChanged: false),
      "an explicit false still applies once")
    let view = source("ios/AppShareMirrorView.swift")
    expect(
      body(view, "func fit(").contains("baseChanged"),
      "fit() must know whether it leaves another base")
  }

  private static func moduleRoot() -> URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()  // tests
      .deletingLastPathComponent()  // appshare-mirror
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
      case "{": depth += 1
      case "}":
        depth -= 1
        if depth == 0 {
          return String(source[source.index(after: open)..<index])
        }
      default: break
      }
      index = source.index(after: index)
    }
    preconditionFailure("unbalanced body: \(signature)")
  }

  private static func theViewCancelsOnACommandOrTouch() {
    let view = source("ios/AppShareMirrorView.swift")
    expect(
      body(view, "override func touchesBegan").contains("cancelZoomAnimation()"),
      "a touch must cancel a running zoom animation")
    for signature in [
      "func fit(animated: Bool)",
      "func setZoom(_ zoom: Double, anchor: MirrorGeometry.Point?, animated: Bool)",
    ] {
      expect(
        body(view, signature).contains("cancelZoomAnimation()"),
        "\(signature) must cancel the previous animation")
    }
    let frame = body(view, "@objc private func zoomAnimationFrame")
    expect(
      frame.contains("animation.target.zoom") && frame.contains("animation.target.pan"),
      "the last display frame must land on the target")
    expect(
      view.contains("link.add(to: .main, forMode: .common)"),
      "the animation must run on display frames")
  }

  /// A pane resize arrives because the Fit/Fill switch moved the picture slot.
  /// Landing on the command's target keeps Fit at 1; cancelling at the last
  /// frame instead sticks the drawing at an intermediate zoom (1.4x).
  private static func aResizeLandsOnTheCommandTarget() {
    let view = source("ios/AppShareMirrorView.swift")
    let resize = body(view, "private func updateViewportGeometry(")
    guard let target = resize.range(of: "animation.target.zoom"),
      let cancel = resize.range(of: "cancelZoomAnimation()")
    else {
      expect(false, "a resize must land on the command target before cancelling")
      return
    }
    expect(
      target.lowerBound < cancel.lowerBound,
      "a resize must land on the command target before cancelling the animation")
  }
}
