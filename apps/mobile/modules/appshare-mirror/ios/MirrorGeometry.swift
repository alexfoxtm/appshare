import Foundation

/// Pure zoom geometry for the shared-window mirror module (§5 of the spec).
/// The Kotlin side implements these same formulas; the §8 vectors hold on
/// iPhone, iPad and Galaxy alike. Sizes in layout units (points); `picture`
/// in stream pixels — only its shape matters. Zoom is a ratio against the
/// aspect fit: zoom 1 is the whole picture fitted in the pane.
///
/// Pointer fractions name a pixel inside the picture, on both platforms and
/// on every pointer path: the far edge is the last pixel's centre,
/// `(pixels - 0.5) / pixels`, capped at `1 - edgeTolerance`. A fraction
/// within `edgeTolerance` of the frame edge counts as on the frame: fitting
/// a 1440-wide picture into a 393 pt pane leaves the fitted edge at
/// 392.99999999999994, so an exactly-on-edge tap can land at -7.23e-17.
enum MirrorGeometry {
  /// Zoom 1 is the aspect fit and the floor. A pinch never goes below it.
  static let minZoom = 1.0
  /// The ceiling is this many times the cover, on every device (§5.2, D1).
  static let magnify = 5.0
  /// Pinch settle band (§5.4). Ends a pinch only; `fitAvailable` never uses
  /// it, and starts, commands and resizes never settle.
  static let pinchSettle = 1.02
  /// Fractions this close to a frame edge are the edge, not the letterbox.
  static let edgeTolerance = 1e-9

  struct Size: Equatable {
    var width: Double
    var height: Double
    static let zero = Size(width: 0, height: 0)
  }

  struct Point: Equatable {
    var x: Double
    var y: Double
    static let zero = Point(x: 0, y: 0)
  }

  struct Rect: Equatable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    static let zero = Rect(x: 0, y: 0, width: 0, height: 0)
  }

  /// False when a side is zero or not finite: nothing is drawn (§5.1).
  static func isDrawable(pane: Size, picture: Size) -> Bool {
    [pane.width, pane.height, picture.width, picture.height]
      .allSatisfy { $0.isFinite && $0 > 0 }
  }

  /// `fit` in §5.1: points per picture pixel at zoom 1. Zero when undrawable.
  static func fitScale(pane: Size, picture: Size) -> Double {
    guard isDrawable(pane: pane, picture: picture) else { return 0 }
    return min(pane.width / picture.width, pane.height / picture.height)
  }

  /// The picture's drawn size at zoom 1, centred in the pane (§5.1).
  static func fittedSize(pane: Size, picture: Size) -> Size {
    let fit = fitScale(pane: pane, picture: picture)
    guard fit > 0 else { return .zero }
    return Size(width: picture.width * fit, height: picture.height * fit)
  }

  /// The zoom at which the picture first covers the pane (§5.1). Always
  /// >= 1; 1 when undrawable or when the shapes already match.
  static func coverZoom(pane: Size, picture: Size) -> Double {
    guard isDrawable(pane: pane, picture: picture) else { return 1 }
    let a = pane.width / picture.width
    let d = pane.height / picture.height
    let lo = min(a, d)
    guard lo.isFinite, lo > 0 else { return 1 }
    return max(a, d) / lo
  }

  /// Five times the cover (§5.2). Callers read `maxZoom`, never compute it.
  static func maxZoom(coverZoom: Double) -> Double {
    coverZoom * magnify
  }

  /// The cover read from the fitted size: the zoom at which the fitted
  /// picture covers the pane on both axes. Equal to `coverZoom(pane:picture:)`
  /// by construction (the fitted size is the picture at the fit scale), for
  /// callers that already hold the fitted size.
  static func coverZoom(pane: Size, fitted: Size) -> Double {
    guard fitted.width > 0, fitted.height > 0, pane.width > 0, pane.height > 0 else {
      return minZoom
    }
    return max(minZoom, pane.width / fitted.width, pane.height / fitted.height)
  }

  /// The drawing a stopped Fill rests on: a Fill never rests under the cover.
  ///
  /// While it travels (the animated Fill from Fit) the drawing keeps its real
  /// zoom so the rectangle and the touch mapping agree on every frame. But a
  /// touch can stop that run where it is, and the mode is still Fill: left
  /// there, the canvas would stay letterboxed with the Fill switch on. The
  /// stroke's end resolves it here - up to the cover, with the pan held to the
  /// cover's limits. A drawing already at or past the cover is returned
  /// exactly, and Fit never calls this.
  static func restingFill(
    zoom: Double, pan: Point, pane: Size, fitted: Size
  ) -> (zoom: Double, pan: Point) {
    let cover = coverZoom(pane: pane, fitted: fitted)
    guard !zoom.isFinite || zoom < cover else { return (zoom, pan) }
    return (cover, clampPan(pan, limits: panLimits(pane: pane, fitted: fitted, zoom: cover)))
  }

  /// Pan half-extents at `zoom` (§5.3). Zero on an axis where the drawn
  /// picture is smaller than the pane.
  static func panLimits(pane: Size, fitted: Size, zoom: Double) -> Point {
    Point(
      x: max(0, (fitted.width * zoom - pane.width) / 2),
      y: max(0, (fitted.height * zoom - pane.height) / 2)
    )
  }

  /// A pan with each non-finite axis read as the centre (0). `min`/`max`
  /// pass NaN through untouched, so a NaN anchor would otherwise be stored
  /// as the pan while the zoom stayed valid.
  private static func finitePan(_ pan: Point) -> Point {
    Point(x: pan.x.isFinite ? pan.x : 0, y: pan.y.isFinite ? pan.y : 0)
  }

  static func clampPan(_ pan: Point, limits: Point) -> Point {
    let safe = finitePan(pan)
    // A NaN limit is no bound at all: read it as the centre so the result is
    // always a pan, never NaN. An infinite limit stays unbounded.
    let limitX = limits.x.isNaN ? 0 : limits.x
    let limitY = limits.y.isNaN ? 0 : limits.y
    return Point(
      x: min(max(safe.x, -limitX), limitX),
      y: min(max(safe.y, -limitY), limitY)
    )
  }

  static func clampZoom(_ zoom: Double, maxZoom: Double) -> Double {
    guard zoom.isFinite else { return minZoom }
    return min(max(zoom, minZoom), maxZoom)
  }

  /// The drawn picture rectangle in pane coordinates (§5.1): the fitted
  /// picture at `zoom`, centred, moved by `pan`.
  static func pictureRect(pane: Size, fitted: Size, zoom: Double, pan: Point) -> Rect {
    let width = fitted.width * zoom
    let height = fitted.height * zoom
    return Rect(
      x: (pane.width - width) / 2 + pan.x,
      y: (pane.height - height) / 2 + pan.y,
      width: width, height: height)
  }

  /// The same rectangle grown about its centre, keeping its shape, until it
  /// covers `pane` on both axes. Fill draws through this: a pane that changed
  /// under a stored zoom can never leave a band on one side. A rectangle that
  /// already covers the pane (a pan included) is returned exactly.
  static func coveringRect(_ rect: Rect, in pane: Size) -> Rect {
    guard rect.width > 0, rect.height > 0, pane.width > 0, pane.height > 0 else { return rect }
    let grow = max(1, pane.width / rect.width, pane.height / rect.height)
    guard grow.isFinite, grow > 1 else { return rect }
    let width = rect.width * grow
    let height = rect.height * grow
    return Rect(
      x: (pane.width - width) / 2, y: (pane.height - height) / 2,
      width: width, height: height)
  }

  /// True once the picture at `zoom` fills the pane on both axes. The Fill
  /// base is a floor, not an instant: an animated Fill from Fit passes through
  /// zooms below the cover, and growing those frames early would show the
  /// cover while touches still map through the smaller zoom.
  static func covers(zoom: Double, pane: Size, fitted: Size) -> Bool {
    guard fitted.width > 0, fitted.height > 0 else { return false }
    return zoom * fitted.width >= pane.width - edgeTolerance
      && zoom * fitted.height >= pane.height - edgeTolerance
  }

  /// The drawn rectangle for a base: Fill is held to the pane once it gets
  /// there, Fit is not - and a Fill still on its way from Fit draws its real
  /// rectangle, so the drawing and the input mapping agree on every frame.
  static func pictureRect(
    pane: Size, fitted: Size, zoom: Double, pan: Point, cover: Bool
  ) -> Rect {
    let rect = pictureRect(pane: pane, fitted: fitted, zoom: zoom, pan: pan)
    guard cover, covers(zoom: zoom, pane: pane, fitted: fitted) else { return rect }
    return coveringRect(rect, in: pane)
  }

  // MARK: - Decoded picture

  /// The visible picture inside a decoded buffer, in top-left pixel
  /// coordinates: the buffer with the codec's clean aperture applied.
  /// `aperture` is the format's clean aperture (`nil` when the format has
  /// none), already in the buffer's top-left space, as
  /// `CMVideoFormatDescriptionGetCleanAperture(_:originIsAtTopLeft:)` returns
  /// it. A missing aperture is the whole buffer.
  ///
  /// The codec aligns its buffers to a block size, so the decoded buffer can
  /// be larger than the picture; the aperture is the real frame, and drawing,
  /// sizing and touch mapping all use it. An aperture that is not finite,
  /// empty or not contained in the buffer is refused (nil): a picture that
  /// cannot be placed fails closed like a decode failure instead of trusting
  /// a rectangle the codec never meant. The Android decoder reads the codec's
  /// crop bounds by the same rule.
  static func cleanPicture(coded: Size, aperture: Rect?) -> Rect? {
    guard coded.width.isFinite, coded.height.isFinite, coded.width > 0, coded.height > 0
    else { return nil }
    guard let aperture else { return Rect(x: 0, y: 0, width: coded.width, height: coded.height) }
    let rect = Rect(
      x: aperture.x.rounded(), y: aperture.y.rounded(),
      width: aperture.width.rounded(), height: aperture.height.rounded())
    guard rect.x.isFinite, rect.y.isFinite, rect.width.isFinite, rect.height.isFinite,
      rect.x >= 0, rect.y >= 0, rect.width > 0, rect.height > 0,
      rect.x + rect.width <= coded.width, rect.y + rect.height <= coded.height
    else { return nil }
    return rect
  }

  /// A top-left-origin pixel rect as a Core Image rect. Core Image's origin is
  /// the picture's bottom-left, so the y axis flips about the buffer's height:
  /// a rect inset `top` from the top comes back `height - top - rect.height`
  /// from the bottom.
  static func imageRect(_ rect: Rect, in coded: Size) -> Rect {
    Rect(
      x: rect.x, y: coded.height - (rect.y + rect.height),
      width: rect.width, height: rect.height)
  }

  // MARK: - Picture placement

  /// The last picture placement applied to the surface. The pinch runs at the
  /// touch rate and a clamped sample repeats the same rectangle; applying it
  /// again would only re-enter Core Animation for the same pixels.
  struct PicturePlacement {
    private var rect = MirrorGeometry.Rect.zero
    private var covering = false
    private var surface = MirrorGeometry.Size.zero
    private var valid = false

    /// Records the placement and answers whether the surface must be told.
    /// The surface's own size is part of the key: a covering rectangle is
    /// grown against it, so a resize needs a fresh placement even when the
    /// host's rectangle did not move.
    mutating func take(
      _ rect: MirrorGeometry.Rect, covering: Bool, surface: MirrorGeometry.Size
    ) -> Bool {
      if valid, rect == self.rect, covering == self.covering, surface == self.surface {
        return false
      }
      self.rect = rect
      self.covering = covering
      self.surface = surface
      valid = true
      return true
    }
  }

  /// One pinch step (§5.4): `from` → `to` with the spacing changing by
  /// `factor`. The point under the fingers stays under them; the result is
  /// held to `1...maxZoom` and to the pan limits. A non-finite focal, pan or
  /// start offset recentres the pan (see `clampPan`) instead of storing NaN.
  static func pinchStep(
    zoom: Double, pan: Point, pane: Size, fitted: Size, maxZoom: Double,
    from: Point, to: Point, factor: Double
  ) -> (zoom: Double, pan: Point) {
    let startZoom = zoom.isFinite && zoom > 0 ? zoom : minZoom
    let next = clampZoom(startZoom * factor, maxZoom: maxZoom)
    let ratio = next / startZoom
    let cx = pane.width / 2
    let cy = pane.height / 2
    // A non-finite anchor poisons `raw` to NaN; clampPan recentres it, so a
    // poisoned anchor never stores NaN and never looks like a valid pan.
    let raw = Point(
      x: to.x - cx - (from.x - cx - pan.x) * ratio,
      y: to.y - cy - (from.y - cy - pan.y) * ratio
    )
    return (next, clampPan(raw, limits: panLimits(pane: pane, fitted: fitted, zoom: next)))
  }

  /// Where a pinch comes to rest when the last finger lifts (§5.4). The
  /// first rule wins when both apply.
  static func settleZoom(_ zoom: Double, coverZoom: Double) -> Double {
    if zoom < pinchSettle { return minZoom }
    if zoom >= coverZoom, zoom < coverZoom * pinchSettle { return coverZoom }
    return zoom
  }

  /// Where a pinch with a frozen base comes to rest (§5.4): the gesture
  /// factor settles to 1 inside the low band, so the drawing rests at the
  /// base - at fit for a Fit stroke, at the cover for a Fill one.
  ///
  /// Only the low band is kept. The absolute cover snap of `settleZoom` is
  /// retired from the gesture path: passing through or ending on the cover
  /// changes no mode, and a Fill stroke already sits on the cover.
  /// `settleZoom` itself stays for the §8 settle vectors and any absolute
  /// reading.
  static func settleStroke(_ zoom: Double, base: Double) -> Double {
    let floor = base.isFinite && base > 0 ? base : minZoom
    guard zoom.isFinite else { return floor }
    return floor * settleZoom(zoom / floor, coverZoom: 1)
  }

  /// A point in the pane as fractions of the frame, **not clamped**. Nil
  /// when the drawn size is not positive or the result is not finite.
  /// Fractions travel to the host's `InputEvent`, which maps them onto the
  /// source itself.
  static func frameFraction(
    point: Point, pane: Size, picture: Size, zoom: Double, pan: Point
  ) -> Point? {
    let fitted = fittedSize(pane: pane, picture: picture)
    let drawnWidth = fitted.width * zoom
    let drawnHeight = fitted.height * zoom
    guard drawnWidth > 0, drawnHeight > 0 else { return nil }
    let left = pane.width / 2 - drawnWidth / 2 + pan.x
    let top = pane.height / 2 - drawnHeight / 2 + pan.y
    let x = (point.x - left) / drawnWidth
    let y = (point.y - top) / drawnHeight
    guard x.isFinite, y.isFinite else { return nil }
    return Point(x: x, y: y)
  }

  /// Both edges count as inside for deciding whether a touch landed on the
  /// frame, with `edgeTolerance` of slack so a fitted edge's rounding is not
  /// mistaken for a letterbox touch; what is sent is clamped by `clampToFrame`.
  static func isInsideFrame(_ fraction: Point) -> Bool {
    fraction.x >= -edgeTolerance && fraction.x <= 1 + edgeTolerance &&
      fraction.y >= -edgeTolerance && fraction.y <= 1 + edgeTolerance
  }

  /// The largest fraction that still names a source pixel. The host indexes
  /// pixels by the fraction, so the far edge is the last pixel's centre; the
  /// cap keeps the value strictly below 1 for the host's exclusive bounds.
  static let lastInterior = 1 - edgeTolerance

  /// The same limit for a known source dimension: the centre of the last
  /// pixel, `(pixels - 0.5) / pixels`, capped at `lastInterior`.
  static func interiorLimit(pixels: Double) -> Double {
    guard pixels.isFinite, pixels > 0 else { return lastInterior }
    return min(lastInterior, max(0, (pixels - 0.5) / pixels))
  }

  /// Each axis held to the frame, the far edge kept inside the last source
  /// pixel when the picture's pixel dimensions are known.
  static func clampToFrame(_ fraction: Point, picture: Size? = nil) -> Point {
    let limitX = picture.map { interiorLimit(pixels: $0.width) } ?? lastInterior
    let limitY = picture.map { interiorLimit(pixels: $0.height) } ?? lastInterior
    return Point(
      x: min(limitX, max(0, fraction.x)),
      y: min(limitY, max(0, fraction.y)))
  }

  /// A scroll event from two frame fractions: `x, y` is the clamped
  /// midpoint, `dx, dy` is `to - from`, signed and not clamped.
  static func frameScroll(
    from: Point, to: Point, picture: Size? = nil
  ) -> (x: Double, y: Double, dx: Double, dy: Double) {
    let mid = clampToFrame(Point(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2), picture: picture)
    return (mid.x, mid.y, to.x - from.x, to.y - from.y)
  }
}

/// An open press: one finger down whose `leftUp` has not been sent yet.
/// `fraction` is the last valid in-frame point and is non-nil exactly while
/// a down is unreleased. The release rule is the only place the press is
/// cleared, so a down is never left without its up — including across a
/// collapsed pane.
struct MirrorPress {
  private(set) var fraction: MirrorGeometry.Point?
  var isDown: Bool { fraction != nil }

  /// Already down, nil, or outside the frame: return nil, change nothing.
  mutating func begin(_ raw: MirrorGeometry.Point?, picture: MirrorGeometry.Size? = nil) -> MirrorGeometry.Point? {
    guard fraction == nil, let raw, MirrorGeometry.isInsideFrame(raw) else { return nil }
    let clamped = MirrorGeometry.clampToFrame(raw, picture: picture)
    fraction = clamped
    return clamped
  }

  /// Not down or nil: return nil, keep the cache. Else store and return the clamp.
  mutating func move(_ raw: MirrorGeometry.Point?, picture: MirrorGeometry.Size? = nil) -> MirrorGeometry.Point? {
    guard fraction != nil, let raw else { return nil }
    let clamped = MirrorGeometry.clampToFrame(raw, picture: picture)
    fraction = clamped
    return clamped
  }

  /// Not down: return nil. Else the clamped raw point, or the cached
  /// fraction when raw is nil. Clears.
  mutating func release(_ raw: MirrorGeometry.Point?, picture: MirrorGeometry.Size? = nil) -> MirrorGeometry.Point? {
    guard fraction != nil else { return nil }
    let result = raw.map { MirrorGeometry.clampToFrame($0, picture: picture) } ?? fraction
    fraction = nil
    return result
  }
}
