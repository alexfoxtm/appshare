import Foundation

// Offline probe for the zoom scroll view's mapping (the iOS scroll-zoom
// design, §2-§4 and §6). It opens no view, socket or wire:
//   swiftc apps/mobile/modules/appshare-mirror/ios/MirrorGeometry.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorZoomMapping.swift \
//     apps/mobile/modules/appshare-mirror/tests/MirrorZoomMappingProbe.swift \
//     -o /tmp/MirrorZoomMappingProbe && /tmp/MirrorZoomMappingProbe
//
// The mapping is the production correspondence between the mirror's pan model
// and UIScrollView's content offset. The source audit at the end holds the
// view's wiring to it; the view is a UIKit subclass an offline probe cannot
// instantiate.

@main
private struct MirrorZoomMappingProbe {
  private static let pane = MirrorGeometry.Size(width: 393, height: 759)
  /// Wide picture: the design's §3.6 vector set.
  private static let picture = MirrorGeometry.Size(width: 1440, height: 900)
  private static let fitted = MirrorGeometry.fittedSize(pane: pane, picture: picture)
  private static let cover = MirrorGeometry.coverZoom(pane: pane, picture: picture)
  private static let ceiling = MirrorGeometry.maxZoom(coverZoom: cover)

  static func main() {
    theBaseTableMatchesTheDesignVectors()
    theOffsetAndThePanRoundTrip()
    theFractionIsTheExistingTapMapping()
    theClampsAreTheScrollViewsOwn()
    theSettleRetiresTheCoverSnap()
    theViewWiresTheScrollView()
    print(
      "PASS mirror zoom mapping: base table, pan round-trip, tap fraction, clamps, "
        + "settle, view wiring")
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

  private static func expectPoint(
    _ actual: MirrorGeometry.Point, _ expected: MirrorGeometry.Point,
    _ label: @autoclosure () -> String, tolerance: Double = 1e-9
  ) {
    expectClose(actual.x, expected.x, tolerance, "\(label()) x")
    expectClose(actual.y, expected.y, tolerance, "\(label()) y")
  }

  private static func drawnSize(at zoom: Double) -> MirrorGeometry.Size {
    MirrorGeometry.Size(width: fitted.width * zoom, height: fitted.height * zoom)
  }

  private static func panLimit(_ drawn: MirrorGeometry.Size) -> MirrorGeometry.Point {
    MirrorGeometry.Point(
      x: max(0, drawn.width - pane.width) / 2, y: max(0, drawn.height - pane.height) / 2)
  }

  // MARK: - The base table

  /// The drawing is the product of the base (Fit = 1, Fill = cover) and the
  /// gesture scale; the zooming view's size is `fitted · base`.
  private struct State {
    var base: Double
    var gesture: Double
    var zoom: Double { base * gesture }
    var drawn: MirrorGeometry.Size {
      MirrorGeometry.Size(width: fitted.width * zoom, height: fitted.height * zoom)
    }
  }

  private static func theBaseTableMatchesTheDesignVectors() {
    expectClose(cover, 3.090076335877863, 1e-12, "the design's cover")
    expectClose(ceiling, 15.450381679389315, 1e-12, "the design's ceiling")

    let fit = State(base: 1, gesture: 1)
    expectClose(fit.zoom, 1, 1e-12, "fit zoom")
    expectClose(fit.drawn.width, 393, 1e-9, "fit width")
    expectClose(fit.drawn.height, 245.625, 1e-9, "fit height")
    expectPoint(
      MirrorZoomMapping.contentOffset(pan: .zero, drawn: fit.drawn, pane: pane), .zero,
      "fit offset")

    let fill = State(base: cover, gesture: 1)
    expectClose(fill.zoom, cover, 1e-12, "fill zoom is the cover")
    expectClose(fill.drawn.width, 1214.4, 1e-9, "fill width")
    expectClose(fill.drawn.height, 759, 1e-9, "fill height")
    expectPoint(
      MirrorZoomMapping.contentOffset(pan: .zero, drawn: fill.drawn, pane: pane),
      MirrorGeometry.Point(x: 410.7, y: 0), "fill offset")

    let fillTwice = State(base: cover, gesture: 2)
    expectClose(fillTwice.zoom, 2 * cover, 1e-12, "fill pinched 2x")
    expectPoint(
      MirrorZoomMapping.contentOffset(pan: .zero, drawn: fillTwice.drawn, pane: pane),
      MirrorGeometry.Point(x: 1017.9, y: 379.5), "fill 2x offset")

    // The same drawing has two factorizations: what the gesture carries is
    // not what the base carries.
    let fitToCover = State(base: 1, gesture: cover)
    expectClose(fitToCover.drawn.width, fill.drawn.width, 1e-9, "one drawing, two factorizations")
    expectClose(fitToCover.drawn.height, fill.drawn.height, 1e-9, "one drawing, two factorizations")

    // The tap fraction at fill, g = 1, tap (0, 379.5) - design §3.6, row 8 of
    // the earlier fit/fill review.
    let tap = MirrorZoomMapping.fraction(
      point: MirrorGeometry.Point(x: 0, y: 379.5),
      contentOffset: MirrorZoomMapping.contentOffset(pan: .zero, drawn: fill.drawn, pane: pane),
      drawn: fill.drawn, pane: pane)!
    expectClose(tap.x, 0.3381916996047431, 1e-12, "the fill tap fraction")
  }

  // MARK: - Pan <-> offset

  private static func theOffsetAndThePanRoundTrip() {
    for zoom in [1.0, cover, 1.5, 4.0, ceiling] {
      let drawn = drawnSize(at: zoom)
      let limit = panLimit(drawn)
      let maxOffset = MirrorGeometry.Point(
        x: max(0, drawn.width - pane.width), y: max(0, drawn.height - pane.height))
      let pans = [
        MirrorGeometry.Point.zero,
        MirrorGeometry.Point(x: limit.x, y: limit.y),
        MirrorGeometry.Point(x: -limit.x, y: -limit.y),
        MirrorGeometry.Point(x: limit.x / 2, y: -limit.y / 2),
      ]
      for pan in pans {
        let offset = MirrorZoomMapping.contentOffset(pan: pan, drawn: drawn, pane: pane)
        expect(offset.x >= -1e-12 && offset.x <= maxOffset.x + 1e-9, "offset x in range")
        expect(offset.y >= -1e-12 && offset.y <= maxOffset.y + 1e-9, "offset y in range")
        let back = MirrorZoomMapping.pan(contentOffset: offset, drawn: drawn, pane: pane)
        expectPoint(back, pan, "pan round trip at zoom \(zoom)")
        // The backward formula is idempotent with the scroll view's clamp:
        // writing the read-back pan always lands on the same offset.
        expectPoint(
          MirrorZoomMapping.contentOffset(pan: back, drawn: drawn, pane: pane), offset,
          "offset idempotent at zoom \(zoom)")
      }
    }
  }

  // MARK: - The tap mapping

  private static func theFractionIsTheExistingTapMapping() {
    let points = [
      MirrorGeometry.Point.zero,
      MirrorGeometry.Point(x: pane.width / 2, y: pane.height / 2),
      MirrorGeometry.Point(x: pane.width, y: pane.height),
      MirrorGeometry.Point(x: 100, y: 500),
    ]
    for zoom in [1.0, cover, 2.5 * cover, ceiling] {
      let drawn = drawnSize(at: zoom)
      let limit = panLimit(drawn)
      for pan in [
        MirrorGeometry.Point.zero,
        MirrorGeometry.Point(x: limit.x, y: -limit.y),
      ] {
        let offset = MirrorZoomMapping.contentOffset(pan: pan, drawn: drawn, pane: pane)
        for point in points {
          guard
            let mapped = MirrorZoomMapping.fraction(
              point: point, contentOffset: offset, drawn: drawn, pane: pane),
            let existing = MirrorGeometry.frameFraction(
              point: point, pane: pane, picture: picture, zoom: zoom, pan: pan)
          else { preconditionFailure("no fraction for \(point) at \(zoom)") }
          expectClose(mapped.x, existing.x, 1e-9, "the scroll transform is the tap transform x")
          expectClose(mapped.y, existing.y, 1e-9, "the scroll transform is the tap transform y")
        }
      }
    }
  }

  // MARK: - Clamps

  private static func theClampsAreTheScrollViewsOwn() {
    let drawn = drawnSize(at: cover)
    let maxOffset = MirrorGeometry.Point(
      x: drawn.width - pane.width, y: drawn.height - pane.height)
    // A pan far past a side writes the scroll view's own extreme.
    expectPoint(
      MirrorZoomMapping.contentOffset(
        pan: MirrorGeometry.Point(x: 1e6, y: -1e6), drawn: drawn, pane: pane),
      MirrorGeometry.Point(x: 0, y: maxOffset.y), "an out-of-range pan clamps")
    // And an offset past the content clamps the pan to its limits.
    let limit = panLimit(drawn)
    expectPoint(
      MirrorZoomMapping.pan(
        contentOffset: MirrorGeometry.Point(x: -1e6, y: 1e6), drawn: drawn, pane: pane),
      MirrorGeometry.Point(x: limit.x, y: -limit.y), "an out-of-range offset clamps")

    // Letterboxed: no offset and no pan on either axis.
    let small = drawnSize(at: 0.5)
    expectPoint(
      MirrorZoomMapping.contentOffset(
        pan: MirrorGeometry.Point(x: 100, y: -100), drawn: small, pane: pane), .zero,
      "a picture smaller than the pane is pinned")
    expectPoint(
      MirrorZoomMapping.pan(
        contentOffset: MirrorGeometry.Point(x: 100, y: -100), drawn: small, pane: pane), .zero,
      "a picture smaller than the pane has no pan")
  }

  // MARK: - Settle

  private static func theSettleRetiresTheCoverSnap() {
    expect(MirrorZoomMapping.settleGesture(1) == 1, "fit stays fit")
    expect(MirrorZoomMapping.settleGesture(1.019) == 1, "the low band settles to fit")
    expect(
      MirrorZoomMapping.settleGesture(MirrorGeometry.pinchSettle) == MirrorGeometry.pinchSettle,
      "the band edge is not inside the band")
    // Exactly on the cover, or just past it, is not a snap target any more:
    // Fit/Fill is a mode, not a reading of the zoom.
    expect(MirrorZoomMapping.settleGesture(cover) == cover, "the cover is not a snap target")
    expect(
      MirrorZoomMapping.settleGesture(cover * 1.01) == cover * 1.01,
      "just above the cover stays")
    // The shared formula keeps its cover rule for the JS mirror and Android.
    expect(
      MirrorGeometry.settleZoom(cover * 1.01, coverZoom: cover) == cover,
      "MirrorGeometry.settleZoom keeps its cover rule")
    expect(
      MirrorZoomMapping.settleGesture(.infinity) == MirrorGeometry.minZoom,
      "a non-finite scale settles to fit")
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

  private static func theViewWiresTheScrollView() {
    let view = source("ios/AppShareMirrorView.swift")
    expect(
      view.contains("final class AppShareMirrorView: ExpoView, UIScrollViewDelegate"),
      "the mirror view is the scroll view's delegate")
    let zooming = body(view, "func viewForZooming(in scrollView: UIScrollView)")
    expect(zooming.contains("return liveSurface"), "the picture surface is the zooming view")
    // Exactly the retired machinery, and no double transform.
    for retired in ["applyTransform(", "MirrorPinchStroke", "settleZoom(", "applyPictureRect("] {
      expect(!view.contains(retired), "the view must not keep \(retired)")
    }
    let configure = body(view, "private func configureZoom(")
    guard let ceilingWrite = configure.range(of: "maximumZoomScale ="),
          let gestureWrite = configure.range(of: "zoomScale = CGFloat(gestureScale)")
    else { preconditionFailure("configureZoom must write the ceiling and the gesture scale") }
    expect(
      ceilingWrite.lowerBound < gestureWrite.lowerBound,
      "the ceiling is written before the gesture scale")
    expect(
      configure.contains("surface.bounds = CGRect("),
      "the base scale is the zooming view's size, never its transform")
    expect(configure.contains("contentSize = CGSize("), "the content size is explicit")
    expect(
      configure.contains("MirrorZoomMapping.contentOffset("),
      "the pan is written through the mapping")
    let pan = body(view, "private func panBy(")
    expect(
      pan.contains("MirrorZoomMapping.contentOffset("),
      "local pan writes the offset through the mapping")
    expect(
      !view.contains("private var zoom = MirrorGeometry.minZoom")
        && !view.contains("private var pan = MirrorGeometry.Point.zero"),
      "the stored zoom/pan pair is retired: the scroll view carries them")
    let mode = body(view, "func inputModeChanged()")
    expect(mode.contains("updatePinchRecognizer()"), "a mode change re-decides the pinch")
    let update = body(view, "private func updatePinchRecognizer()")
    expect(update.contains("inputMode != .touchpad"), "Touchpad mode disables the pinch")
    let begin = body(view, "func scrollViewWillBeginZooming(")
    expect(
      begin.contains("strokeMode") && begin.contains(".scroll"),
      "a decided Mac scroll cannot be interrupted by the pinch")

    let scroll = source("ios/MirrorZoomScrollView.swift")
    expect(
      scroll.contains("panGestureRecognizer.isEnabled = false"),
      "one owner for pan: the scroll view's pan stays off")
    expect(
      scroll.contains("cancelsTouchesInView = false"),
      "the pinch must not cancel the mirror's raw touch stream")

    let surface = source("ios/MirrorPictureSurface.swift")
    expect(
      !surface.contains("applyPictureRect"),
      "the surface no longer takes a rect from the mirror")
    expect(
      surface.contains("pictureLayer.frame = bounds"),
      "the picture fills the scroll view's zooming view")
  }
}
