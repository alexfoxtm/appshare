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
    fillRestsAtTheCoverAfterAnInterruption()
    theCleanPictureIsTheRealFrame()
    print(
      "MIRROR GEOMETRY PROBE: fit edge, ulp tolerance, far edge, fill cover, "
        + "resting fill, clean picture passed")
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

  /// A Fill stopped by a touch never rests letterboxed: the stroke's end
  /// resolves it to the cover, and the drawn rect then covers the viewport on
  /// both axes, centred. The viewport is the window minus a nonzero top inset
  /// and a bottom safe inset - the content rect the viewer really draws in -
  /// so a Fill computed for the window's outer edge is not good enough.
  private static func fillRestsAtTheCoverAfterAnInterruption() {
    let insets = (top: 59.0, bottom: 34.0)
    let cases: [(window: MirrorGeometry.Size, picture: MirrorGeometry.Size)] = [
      (size(393, 852), size(1512, 982)),
      (size(820, 1180), size(1512, 982)),
      (size(1294, 848), size(1512, 982)),
      (size(393, 852), size(600, 1300)),
    ]
    for (window, picture) in cases {
      let viewport = size(window.width, window.height - insets.top - insets.bottom)
      precondition(viewport.height > 0, "the inset viewport is drawable")
      let fitted = MirrorGeometry.fittedSize(pane: viewport, picture: picture)
      let cover = MirrorGeometry.coverZoom(pane: viewport, picture: picture)
      // The fitted cover and the picture cover are one number.
      precondition(
        abs(MirrorGeometry.coverZoom(pane: viewport, fitted: fitted) - cover) < 1e-12,
        "cover from the fitted size matches cover from the picture")
      // A Fill run stopped 40% of the way from Fit: its real rect is still
      // letterboxed on at least the limiting axis.
      let interrupted = MirrorGeometry.minZoom
        + (cover - MirrorGeometry.minZoom) * 0.4
      let travelling = MirrorGeometry.pictureRect(
        pane: viewport, fitted: fitted, zoom: interrupted, pan: .zero)
      precondition(
        travelling.width < viewport.width || travelling.height < viewport.height,
        "an interrupted Fill really is letterboxed: \(travelling) in \(viewport)")
      // Resting: up to the cover, pan held to the cover's limits.
      let resting = MirrorGeometry.restingFill(
        zoom: interrupted, pan: .zero, pane: viewport, fitted: fitted)
      precondition(abs(resting.zoom - cover) < 1e-12, "a stopped Fill rests at the cover")
      let rect = MirrorGeometry.pictureRect(
        pane: viewport, fitted: fitted, zoom: resting.zoom, pan: resting.pan, cover: true)
      precondition(
        rect.width >= viewport.width - 1e-9 && rect.height >= viewport.height - 1e-9,
        "Fill covers the inset viewport on both axes: \(rect) in \(viewport)")
      precondition(
        abs(rect.x - (-(rect.x + rect.width - viewport.width))) < 1e-9, "Fill is centred in x")
      precondition(
        abs(rect.y - (-(rect.y + rect.height - viewport.height))) < 1e-9, "Fill is centred in y")
      // Already covering: returned exactly, pan included.
      let panned = MirrorGeometry.Point(x: 12, y: -8)
      let kept = MirrorGeometry.restingFill(
        zoom: cover * 1.5, pan: panned, pane: viewport, fitted: fitted)
      precondition(kept.zoom == cover * 1.5 && kept.pan == panned, "a covering Fill is kept")
      // Fit stays aspect-fit in the same viewport: inside it, centred, and
      // touching one axis - the base change never moves Fit.
      let fit = MirrorGeometry.pictureRect(
        pane: viewport, fitted: fitted, zoom: MirrorGeometry.minZoom, pan: .zero)
      precondition(
        fit.width <= viewport.width + 1e-9 && fit.height <= viewport.height + 1e-9,
        "Fit stays inside the inset viewport")
      precondition(
        abs(fit.width - viewport.width) < 1e-9 || abs(fit.height - viewport.height) < 1e-9,
        "Fit touches its limiting axis")
      precondition(
        abs(fit.x - (-(fit.x + fit.width - viewport.width))) < 1e-9, "Fit is centred in x")
      precondition(
        abs(fit.y - (-(fit.y + fit.height - viewport.height))) < 1e-9, "Fit is centred in y")
    }
  }

  /// The decoded buffer is block-aligned; the clean aperture is the picture.
  /// A buffer with a nonzero top inset and a bottom band resolves to the real
  /// frame, and its Core Image rect puts the top inset at the bottom:
  /// `y = coded.height - top - height` is the bottom band.
  private static func theCleanPictureIsTheRealFrame() {
    let coded = size(1536, 992)
    // The picture is 1512x982, 8 in from the left, 4 down from the top.
    let aperture = MirrorGeometry.Rect(x: 8, y: 4, width: 1512, height: 982)
    let top = aperture.y
    let bottom = coded.height - (aperture.y + aperture.height)
    precondition(top == 4 && bottom == 6, "the buffer really has both insets")
    guard let clean = MirrorGeometry.cleanPicture(coded: coded, aperture: aperture) else {
      preconditionFailure("a valid aperture is accepted")
    }
    precondition(clean == aperture, "the clean picture is the aperture")
    let image = MirrorGeometry.imageRect(clean, in: coded)
    precondition(image.x == 8 && image.width == 1512 && image.height == 982)
    precondition(image.y == bottom, "the Core Image y is the bottom band: \(image.y)")
    // No aperture: the whole buffer, as before.
    precondition(
      MirrorGeometry.cleanPicture(coded: coded, aperture: nil)
        == MirrorGeometry.Rect(x: 0, y: 0, width: 1536, height: 992))
    // Fractional offsets round to whole pixels; a rounded rect is still checked.
    precondition(
      MirrorGeometry.cleanPicture(
        coded: coded, aperture: MirrorGeometry.Rect(x: 0.4, y: 3.6, width: 1511.5, height: 981.6))
        == MirrorGeometry.Rect(x: 0, y: 4, width: 1512, height: 982))
    // An aperture that cannot be placed is refused, never trusted:
    for bad in [
      MirrorGeometry.Rect(x: -1, y: 0, width: 100, height: 100),
      MirrorGeometry.Rect(x: 0, y: 0, width: 0, height: 100),
      MirrorGeometry.Rect(x: 0, y: 0, width: .nan, height: 100),
      MirrorGeometry.Rect(x: 0, y: 0, width: 1536, height: 992.5),
      MirrorGeometry.Rect(x: 1500, y: 0, width: 100, height: 100),
      MirrorGeometry.Rect(x: 0, y: .infinity, width: 100, height: 100),
    ] {
      precondition(
        MirrorGeometry.cleanPicture(coded: coded, aperture: bad) == nil,
        "an unusable aperture is refused: \(bad)")
    }
    // An undrawable buffer is refused even without an aperture.
    precondition(MirrorGeometry.cleanPicture(coded: size(0, 100), aperture: nil) == nil)
  }
}
