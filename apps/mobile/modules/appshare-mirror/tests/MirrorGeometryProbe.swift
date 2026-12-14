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
    print("MIRROR GEOMETRY PROBE: fit edge, ulp tolerance, far edge passed")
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
}
