import Foundation

// Offline probe for the iOS pinch's apply path (no device, no socket, no shell,
// no user data):
//   swiftc apps/mobile/modules/appshare-mirror/ios/MirrorGeometry.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorPinch.swift \
//     apps/mobile/modules/appshare-mirror/tests/MirrorPinchTraceProbe.swift \
//     -o /tmp/MirrorPinchTraceProbe && /tmp/MirrorPinchTraceProbe
//
// It proves the two things a per-sample path must not get wrong, with the real
// production models:
//
// - MirrorGeometry.PicturePlacement is the surface's change gate: a repeated
//   rectangle is not applied again, while a new rectangle, a Fit/Fill flip or
//   a surface resize is. The pinch runs at the touch rate, so a clamped sample
//   repeating the same drawing must stay free.
// - A Fit<->Fill base change is one drawing, and the source point under the
//   pane centre stays under it (setZoom anchors at the centre).
//
// The view is a UIKit/ExpoModulesCore subclass and cannot be instantiated by
// an offline swiftc probe, so its wiring is audited in the source at the end,
// the way MirrorBaseScaleProbe does it.

@main
private struct MirrorPinchTraceProbe {
  private static let pane = MirrorGeometry.Size(width: 400, height: 800)
  /// Wide picture: cover 3.2, ceiling 16.
  private static let wide = MirrorGeometry.Size(width: 1440, height: 900)
  private static let fitted = MirrorGeometry.fittedSize(pane: pane, picture: wide)
  private static let cover = MirrorGeometry.coverZoom(pane: pane, picture: wide)
  private static let ceiling = MirrorGeometry.maxZoom(coverZoom: cover)
  private static let mid = MirrorGeometry.Point(x: 200, y: 400)

  static func main() {
    thePlacementGateAppliesOnlyANewPlacement()
    aBaseChangeIsOnePlacementAndKeepsTheCentreAnchor()
    aFitStrokeCrossingTheCoverAddsNoExtraPlacement()
    theViewGatesTheSurfaceAndBuildsNoArrayPerSample()
    print(
      "PASS mirror pinch trace: placement gate (repeat/new/cover flip/resize), "
        + "one base-change drawing, centre anchor, per-sample source shape")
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

  /// What reaches the surface: one counter per applied placement. The real
  /// layer write is UIKit; the gate in front of it is pure.
  private struct SurfaceTrace {
    var placement = MirrorGeometry.PicturePlacement()
    private(set) var applies = 0

    mutating func offer(
      _ rect: MirrorGeometry.Rect, covering: Bool,
      surface: MirrorGeometry.Size = MirrorGeometry.Size(width: 400, height: 800)
    ) -> Bool {
      guard placement.take(rect, covering: covering, surface: surface) else { return false }
      applies += 1
      return true
    }
  }

  // MARK: - The placement gate

  private static func thePlacementGateAppliesOnlyANewPlacement() {
    var trace = SurfaceTrace()
    let rect = MirrorGeometry.Rect(x: 0, y: 275, width: 400, height: 250)
    expect(trace.offer(rect, covering: false), "the first placement applies")
    expect(!trace.offer(rect, covering: false), "a repeated sample applies nothing")
    expect(!trace.offer(rect, covering: false), "however often it repeats")
    expect(trace.applies == 1, "exactly one application so far")

    // A Fit/Fill flip at the same rectangle is a new placement: the surface
    // grows a Fill rect against its own bounds.
    expect(trace.offer(rect, covering: true), "a covering flip applies")
    expect(trace.applies == 2, "the flip drew once")
    expect(!trace.offer(rect, covering: true), "the flipped placement repeats free")

    // A new rectangle applies.
    let moved = MirrorGeometry.Rect(x: 10, y: 275, width: 400, height: 250)
    expect(trace.offer(moved, covering: true), "a moved rect applies")
    expect(trace.applies == 3, "the move drew once")

    // A surface resize applies even when the host rect did not move: the
    // covering rect is grown against the surface's own size.
    expect(
      trace.offer(
        moved, covering: true, surface: MirrorGeometry.Size(width: 800, height: 1600)),
      "a surface resize applies")
    expect(trace.applies == 4, "the resize drew once")
    expect(
      !trace.offer(
        moved, covering: true, surface: MirrorGeometry.Size(width: 800, height: 1600)),
      "the resized placement repeats free")
  }

  // MARK: - A base change

  private static func aBaseChangeIsOnePlacementAndKeepsTheCentreAnchor() {
    // A zoomed Fit drawing with a pan: Fill's setZoom(cover, anchor: nil) steps
    // about the pane centre.
    let startZoom = 2.0
    let startPan = MirrorGeometry.Point(x: 100, y: 0)
    let step = MirrorGeometry.pinchStep(
      zoom: startZoom, pan: startPan, pane: pane, fitted: fitted, maxZoom: ceiling,
      from: mid, to: mid, factor: cover / startZoom)
    expect(step.zoom > startZoom, "Fill moves to the cover from a zoomed Fit drawing")
    expectClose(step.zoom, cover, 1e-12, "Fill lands on the cover")

    // The point under the pane centre is the same before and after: the base
    // change re-references the scale, it does not recentre the content.
    guard
      let before = MirrorGeometry.frameFraction(
        point: mid, pane: pane, picture: wide, zoom: startZoom, pan: startPan),
      let after = MirrorGeometry.frameFraction(
        point: mid, pane: pane, picture: wide, zoom: step.zoom, pan: step.pan)
    else { preconditionFailure("the centre must map") }
    expectClose(after.x, before.x, 1e-12, "anchor x across the base change")
    expectClose(after.y, before.y, 1e-12, "anchor y across the base change")

    // One base change is one new placement: the old drawing, then the new
    // one, then nothing while it repeats.
    var trace = SurfaceTrace()
    let fitRect = MirrorGeometry.pictureRect(
      pane: pane, fitted: fitted, zoom: startZoom, pan: startPan)
    let fillRect = MirrorGeometry.pictureRect(
      pane: pane, fitted: fitted, zoom: step.zoom, pan: step.pan)
    expect(trace.offer(fitRect, covering: false), "the Fit drawing applies")
    expect(trace.offer(fillRect, covering: true), "the Fill drawing applies once")
    expect(trace.applies == 2, "one drawing per base, no double redraw")
    expect(!trace.offer(fillRect, covering: true), "a repeated Fill sample is free")
  }

  // MARK: - Cover crossing

  private static func aFitStrokeCrossingTheCoverAddsNoExtraPlacement() {
    // Walk a Fit stroke from 1 to past the cover: every sample is a new
    // placement while the state moves, and crossing the cover is not a
    // special redraw (the base never changes).
    let stroke = MirrorPinchStroke(
      pane: pane, picture: wide, ceiling: ceiling,
      startZoom: MirrorGeometry.minZoom, startPan: .zero, spacing: 100, mid: mid)
    var trace = SurfaceTrace()
    var spacing = 100.0
    var samples = 0
    var crossed = false
    for _ in 0..<80 {
      let before = stroke.zoom
      spacing *= 1.03
      expect(stroke.sample(spacing: spacing, mid: mid), "the sample applies")
      samples += 1
      if before < cover && stroke.zoom >= cover { crossed = true }
      let rect = MirrorGeometry.pictureRect(
        pane: pane, fitted: fitted, zoom: stroke.zoom,
        pan: MirrorGeometry.Point(x: stroke.pan.x, y: stroke.pan.y))
      expect(trace.offer(rect, covering: false), "each distinct sample applies once")
    }
    expect(crossed, "the walk must cross the cover")
    expect(trace.applies == samples, "one placement per distinct sample across the cover")
  }

  // MARK: - The view's wiring (source audit)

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

  /// The text between the braces of the first declaration containing
  /// `signature`: exact for a member whose body is all this probe cares about.
  private static func bracedBody(_ source: String, _ signature: String) -> String {
    guard let start = source.range(of: signature),
          let open = source[start.upperBound...].firstIndex(of: "{")
    else {
      preconditionFailure("missing declaration: \(signature)")
    }
    var depth = 0
    var index = open
    while index < source.endIndex {
      switch source[index] {
      case "{": depth += 1
      case "}":
        depth -= 1
        if depth == 0 { return String(source[source.index(after: open)..<index]) }
      default: break
      }
      index = source.index(after: index)
    }
    preconditionFailure("unbalanced body: \(signature)")
  }

  private static func theViewGatesTheSurfaceAndBuildsNoArrayPerSample() {
    let view = source("ios/AppShareMirrorView.swift")
    let sync = memberBody(view, "func syncLivePictureGeometry()")
    guard let gate = sync.range(of: "placement.take("),
          let apply = sync.range(of: "applyPictureRect(")
    else {
      preconditionFailure("syncLivePictureGeometry must gate the surface write")
    }
    expect(gate.lowerBound < apply.lowerBound, "the gate decides before the surface is told")

    // The per-sample path builds no [Point] array: one pass over the two
    // touches. These are the functions that run on every move.
    for signature in [
      "private func applyTwoFingerMove()", "private func classifyTwoFinger()",
      "private func rebaselineTwoFinger()",
    ] {
      let body = memberBody(view, signature)
      expect(body.contains("twoFingerGeometry()"), "\(signature) reads the two touches in one pass")
      expect(!body.contains("activeTouches.values.map"), "\(signature) builds no array")
    }
    // The helper is the per-sample path itself: an array built inside it would
    // pass every caller check above, so inspect its body directly and require
    // the one-pass loop with no allocating combinator.
    let helper = bracedBody(view, "private func twoFingerGeometry()")
    expect(
      helper.contains("for at in activeTouches.values"),
      "twoFingerGeometry iterates the touches in one pass")
    for allocating in [".map(", ".compactMap(", ".filter(", ".sorted(", "Array("] {
      expect(
        !helper.contains(allocating),
        "twoFingerGeometry must not build an array or sequence (\(allocating))")
    }
    let moved = bracedBody(view, "override func touchesMoved(")
    expect(!moved.contains("activeTouches.values.map"), "touchesMoved builds no array")
    expect(moved.contains("twoFingerGeometry()"), "touchesMoved reads the two touches in one pass")
  }
}
