import Foundation

// Offline probe for the pure MirrorGeometry formulas. It opens no view,
// socket or wire:
//   swiftc apps/mobile/modules/appshare-mirror/ios/MirrorGeometry.swift \
//     apps/mobile/modules/appshare-mirror/tests/MirrorGeometryProbe.swift \
//     -o /tmp/MirrorGeometryProbe && /tmp/MirrorGeometryProbe

@main
private struct MirrorGeometryProbe {
  static func main() {
    fitEdgeTapsAreInside()
    oneUlpPastTheEdgeIsInside()
    farEdgeNamesTheLastPixelCentre()
    fillCoversThePane()
    print("MIRROR GEOMETRY PROBE: fit edge, ulp tolerance, far edge, fill cover passed")
  }

  private static func point(_ x: Double, _ y: Double) -> MirrorGeometry.Point {
    MirrorGeometry.Point(x: x, y: y)
  }

  private static func size(_ width: Double, _ height: Double) -> MirrorGeometry.Size {
    MirrorGeometry.Size(width: width, height: height)
  }

  private static func fitEdgeTapsAreInside() {
    // 393 pt pane, 1440 px picture: the fitted width is 392.99999999999994.
    let pane = size(393, 759)
    let picture = size(1440, 900)
    let fitted = MirrorGeometry.fittedSize(pane: pane, picture: picture)
    precondition(fitted.width < 393, "the fit edge really is not exactly 393")
    let middle = pane.height / 2
    let left = MirrorGeometry.frameFraction(
      point: point(0, middle), pane: pane, picture: picture, zoom: 1, pan: .zero)!
    let right = MirrorGeometry.frameFraction(
      point: point(pane.width, middle), pane: pane, picture: picture, zoom: 1, pan: .zero)!
    precondition(left.x < 0, "the near fit edge really is a few ulps out: \(left.x)")
    precondition(right.x > 1, "the far fit edge really is a few ulps out: \(right.x)")
    precondition(MirrorGeometry.isInsideFrame(left))
    precondition(MirrorGeometry.isInsideFrame(right))
    // The letterbox above the picture is still outside.
    let bar = MirrorGeometry.frameFraction(
      point: point(pane.width / 2, 0), pane: pane, picture: picture, zoom: 1, pan: .zero)!
    precondition(!MirrorGeometry.isInsideFrame(bar))
  }

  private static func oneUlpPastTheEdgeIsInside() {
    let ulp = 1.0.ulp
    precondition(MirrorGeometry.isInsideFrame(point(-ulp, 0.5)))
    precondition(MirrorGeometry.isInsideFrame(point(1 + ulp, 0.5)))
    precondition(MirrorGeometry.isInsideFrame(point(0.5, -ulp)))
    precondition(MirrorGeometry.isInsideFrame(point(0.5, 1 + ulp)))
    // A real miss is still a miss.
    precondition(!MirrorGeometry.isInsideFrame(point(-1e-6, 0.5)))
    precondition(!MirrorGeometry.isInsideFrame(point(1 + 1e-6, 0.5)))
    precondition(!MirrorGeometry.isInsideFrame(point(0.5, -1e-6)))
    precondition(!MirrorGeometry.isInsideFrame(point(0.5, 1 + 1e-6)))
  }

  private static func farEdgeNamesTheLastPixelCentre() {
    let picture = size(1440, 900)
    let far = MirrorGeometry.clampToFrame(point(1, 1), picture: picture)
    precondition(far == point((1440 - 0.5) / 1440, (900 - 0.5) / 900))
    precondition(MirrorGeometry.clampToFrame(point(1, 1)) == point(1 - 1e-9, 1 - 1e-9))
    // The press stores the clamped point, so no pointer ever sends exactly 1.
    var press = MirrorPress()
    precondition(press.begin(point(1, 1), picture: picture) == far)
    precondition(press.release(nil, picture: picture) == far)
  }

  /// Fill is aspect-fill: the drawn rect covers the pane on both axes, is
  /// centred, and keeps the picture's shape. Fit is untouched.
  private static func fillCoversThePane() {
    let cases: [(MirrorGeometry.Size, MirrorGeometry.Size)] = [
      (size(393, 852), size(1512, 982)),
      (size(393, 852), size(600, 1300)),
      (size(852, 393), size(1512, 982)),
      (size(832, 1250), size(1440, 900)),
    ]
    for (pane, picture) in cases {
      let fitted = MirrorGeometry.fittedSize(pane: pane, picture: picture)
      let cover = MirrorGeometry.coverZoom(pane: pane, picture: picture)
      let rect = MirrorGeometry.pictureRect(
        pane: pane, fitted: fitted, zoom: cover, pan: .zero, cover: true)
      precondition(rect.width >= pane.width - 1e-9, "Fill covers the width: \(rect) in \(pane)")
      precondition(rect.height >= pane.height - 1e-9, "Fill covers the height: \(rect) in \(pane)")
      precondition(abs(rect.x - (-(rect.x + rect.width - pane.width))) < 1e-9, "centred in x")
      precondition(abs(rect.y - (-(rect.y + rect.height - pane.height))) < 1e-9, "centred in y")
      let shape = rect.width / rect.height
      precondition(
        abs(shape - picture.width / picture.height) < 1e-9, "keeps the picture's shape")
    }
    // A rect computed for a stale (shorter) pane grows to cover the real one
    // instead of leaving bands at the right and bottom.
    let stalePane = size(393, 400)
    let picture = size(1512, 982)
    let stale = MirrorGeometry.pictureRect(
      pane: stalePane, fitted: MirrorGeometry.fittedSize(pane: stalePane, picture: picture),
      zoom: MirrorGeometry.coverZoom(pane: stalePane, picture: picture), pan: .zero)
    let real = size(393, 852)
    let covered = MirrorGeometry.coveringRect(stale, in: real)
    precondition(covered.width >= real.width - 1e-9 && covered.height >= real.height - 1e-9)
    precondition(abs(covered.x - (-(covered.x + covered.width - real.width))) < 1e-9)
    precondition(abs(covered.y - (-(covered.y + covered.height - real.height))) < 1e-9)
    // Already covering: returned exactly, pan included.
    let panned = MirrorGeometry.Rect(x: 10, y: -20, width: real.width + 40, height: real.height + 40)
    precondition(MirrorGeometry.coveringRect(panned, in: real) == panned)
    // Fit keeps its centred bars: the cover rule never runs for it.
    let fit = MirrorGeometry.pictureRect(pane: real, fitted: size(393, 255), zoom: 1, pan: .zero)
    precondition(fit == MirrorGeometry.Rect(x: 0, y: (852 - 255) / 2, width: 393, height: 255))
  }
}
