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
    theViewCancelsOnACommandOrTouch()
    print(
      "PASS mirror zoom animation: under 300 ms, at least four 60 Hz frames, "
        + "exact target, anchor held both ways, cancelled by a command or touch")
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

  // MARK: - The view wiring (source audit)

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
}
