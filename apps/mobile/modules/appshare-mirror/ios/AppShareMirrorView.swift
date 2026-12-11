import ExpoModulesCore
import UIKit

/// The native view that draws the picture and takes touches (§4.4). Its
/// bounds are the pane. The native side owns the pinch: JavaScript is not in
/// the gesture loop, it hears the result in `onViewportChange`.
///
/// Touches: one finger is the Mac's (tap, hold, drag). Two fingers are a
/// pinch when their spacing changes more than their midpoint moves, and the
/// Mac's scroll otherwise — decided once per stroke. Three fingers cancel
/// the pinch and put the zoom back where the stroke found it. Every touch
/// that goes to the Mac is mapped back through the zoom and pan first.
final class AppShareMirrorView: ExpoView {
  enum ShareTarget: String {
    case screen, window
  }

  struct Stroke {
    var zoom: Double
    var pan: MirrorGeometry.Point
  }

  let onViewportChange = EventDispatcher()
  let onPictureReady = EventDispatcher()

  var startAt: String = "fit" {
    didSet { if startAt != "fit" && startAt != "cover" { startAt = "fit" } }
  }
  var pinchEnabled = true

  private var pane = MirrorGeometry.Size.zero
  private var picture: MirrorGeometry.Size?
  private var target: ShareTarget = .screen
  private var zoom = MirrorGeometry.minZoom
  private var pan = MirrorGeometry.Point.zero
  private var gesture = "idle"

  private var didEmitMount = false
  private var appliedFrameId = -1
  private var activeTouches: [UITouch: CGPoint] = [:]
  private var strokeMode: StrokeMode = .none
  private var strokeStart = Stroke(zoom: MirrorGeometry.minZoom, pan: .zero)
  private var strokeSpacing: Double = 0
  private var strokeMidpoint: MirrorGeometry.Point = .zero
  private var lastMidpoint: MirrorGeometry.Point = .zero
  private var lastSpacing: Double = 0

  private enum StrokeMode { case none, pointer, pinch, scroll }

  private var session: MirrorSession { MirrorSessionStore.shared.session }

  private var coverZoom: Double {
    guard let picture else { return 1 }
    return MirrorGeometry.coverZoom(pane: pane, picture: picture)
  }

  private var maxZoom: Double { MirrorGeometry.maxZoom(coverZoom: coverZoom) }

  // MARK: - Attach

  func attach() {
    session.onFirstFrame = { [weak self] id, size, target in
      self?.applyFirstFrame(id: id, size: size, target: target)
    }
    session.onShareEnded = { [weak self] in self?.clearPicture() }
    // A view that mounts onto a running share gets both without waiting for
    // a new frame (§4.4, check 13). The frame id keeps a re-attach from
    // replaying a share the view already drew.
    if let last = session.lastFrame, last.id != appliedFrameId {
      applyFirstFrame(id: last.id, size: last.size, target: last.target)
    }
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window == nil { detach() }
  }

  func detach() {
    session.onFirstFrame = nil
    session.onShareEnded = nil
  }

  // MARK: - State

  private func applyFirstFrame(id: Int, size: MirrorGeometry.Size, target: ShareTarget) {
    appliedFrameId = id
    self.picture = size
    self.target = target
    // A window share always starts at fit and ignores `startAt`; a screen
    // share starts at `startAt`. Read once here, never on rotation (§5.5).
    if target == .window || startAt == "fit" {
      zoom = MirrorGeometry.minZoom
    } else {
      zoom = MirrorGeometry.coverZoom(pane: pane, picture: size)
    }
    pan = .zero
    gesture = "idle"
    sendViewportChange()
    onPictureReady(["picture": ["width": size.width, "height": size.height]])
  }

  private func clearPicture() {
    picture = nil
    zoom = MirrorGeometry.minZoom
    pan = .zero
    gesture = "idle"
    activeTouches.removeAll()
    strokeMode = .none
    sendViewportChange()
  }

  // MARK: - Viewport

  func currentViewport() -> [String: Any] {
    guard let picture, MirrorGeometry.isDrawable(pane: pane, picture: picture) else {
      return [
        "pictureReady": false, "zoom": 1, "minZoom": 1,
        "coverZoom": 1, "maxZoom": MirrorGeometry.magnify,
        "canZoom": false, "pan": ["x": 0, "y": 0],
        "pane": ["width": pane.width, "height": pane.height],
        "picture": ["width": 0, "height": 0],
        "fitted": ["width": 0, "height": 0],
        "visible": ["x": 0, "y": 0, "width": 0, "height": 0],
        "isFit": false, "isCover": false, "fitAvailable": false,
        "gesture": gesture,
      ]
    }
    let cover = MirrorGeometry.coverZoom(pane: pane, picture: picture)
    let max = MirrorGeometry.maxZoom(coverZoom: cover)
    let clamped = MirrorGeometry.clampZoom(zoom, maxZoom: max)
    let fitted = MirrorGeometry.fittedSize(pane: pane, picture: picture)
    let settledPan = clamped == MirrorGeometry.minZoom
      ? MirrorGeometry.Point.zero
      : MirrorGeometry.clampPan(
        pan, limits: MirrorGeometry.panLimits(pane: pane, fitted: fitted, zoom: clamped))
    let drawnWidth = fitted.width * clamped
    let drawnHeight = fitted.height * clamped
    let left = pane.width / 2 - drawnWidth / 2 + settledPan.x
    let top = pane.height / 2 - drawnHeight / 2 + settledPan.y
    let shownLeft = max(0, left)
    let shownTop = max(0, top)
    let shownRight = min(pane.width, left + drawnWidth)
    let shownBottom = min(pane.height, top + drawnHeight)
    return [
      "pictureReady": true, "zoom": clamped, "minZoom": 1,
      "coverZoom": cover, "maxZoom": max, "canZoom": true,
      "pan": ["x": settledPan.x, "y": settledPan.y],
      "pane": ["width": pane.width, "height": pane.height],
      "picture": ["width": picture.width, "height": picture.height],
      "fitted": ["width": fitted.width, "height": fitted.height],
      "visible": [
        "x": min(1, max(0, (shownLeft - left) / drawnWidth)),
        "y": min(1, max(0, (shownTop - top) / drawnHeight)),
        "width": min(1, max(0, (shownRight - shownLeft) / drawnWidth)),
        "height": min(1, max(0, (shownBottom - shownTop) / drawnHeight)),
      ],
      "isFit": clamped == MirrorGeometry.minZoom,
      "isCover": clamped == cover,
      // No threshold in it: the pan limits at zoom 1 are zero on both axes,
      // so `zoom > 1` covers every moved picture too (§4.4).
      "fitAvailable": clamped > MirrorGeometry.minZoom,
      "gesture": gesture,
    ]
  }

  private func sendViewportChange() {
    onViewportChange(currentViewport())
  }

  // MARK: - Commands

  func fit(animated: Bool) -> [String: Any] {
    guard picture != nil else { return currentViewport() }
    zoom = MirrorGeometry.minZoom
    pan = .zero
    gesture = "idle"
    sendViewportChange()
    return currentViewport()
  }

  func setZoom(_ zoom: Double, anchor: MirrorGeometry.Point?, animated: Bool) throws -> [String: Any] {
    guard let picture, MirrorGeometry.isDrawable(pane: pane, picture: picture) else {
      throw MirrorModuleError.noPicture
    }
    let max = MirrorGeometry.maxZoom(coverZoom: coverZoom)
    let next = MirrorGeometry.clampZoom(zoom, maxZoom: max)
    if next == MirrorGeometry.minZoom {
      self.zoom = next
      pan = .zero
    } else {
      let fitted = MirrorGeometry.fittedSize(pane: pane, picture: picture)
      let at = anchor ?? MirrorGeometry.Point(x: pane.width / 2, y: pane.height / 2)
      // A set about an anchor is a pinch whose midpoint never moved (§5.4).
      let step = MirrorGeometry.pinchStep(
        zoom: self.zoom, pan: pan, pane: pane, fitted: fitted, maxZoom: max,
        from: at, to: at, factor: next / self.zoom)
      self.zoom = next
      pan = step.pan
    }
    sendViewportChange()
    return currentViewport()
  }

  func zoomBy(_ factor: Double, anchor: MirrorGeometry.Point?, animated: Bool) throws -> [String: Any] {
    guard picture != nil else { throw MirrorModuleError.noPicture }
    return try setZoom(zoom * factor, anchor: anchor, animated: animated)
  }

  // MARK: - Layout (§5.5)

  override func layoutSubviews() {
    super.layoutSubviews()
    let next = MirrorGeometry.Size(width: Double(bounds.width), height: Double(bounds.height))
    if next != pane {
      paneDidChange(next)
    }
    if !didEmitMount {
      didEmitMount = true
      // Mount delivery: the current viewport once. When a frame of the
      // current share is already drawn, `attach()` has emitted the picture
      // event right after it.
      sendViewportChange()
    }
  }

  private func paneDidChange(_ next: MirrorGeometry.Size) {
    let oldCover = picture.map { MirrorGeometry.coverZoom(pane: pane, picture: $0) }
    let oldPane = pane
    pane = next
    guard let picture else {
      session.paneDidChange(next, fps: preferredFPS, localCursor: true)
      return
    }
    let cover = MirrorGeometry.coverZoom(pane: next, picture: picture)
    let max = MirrorGeometry.maxZoom(coverZoom: cover)
    let fitted = MirrorGeometry.fittedSize(pane: next, picture: picture)
    let scaleX = oldPane.width > 0 ? next.width / oldPane.width : 1
    let scaleY = oldPane.height > 0 ? next.height / oldPane.height : 1
    let scaled = MirrorGeometry.Point(x: pan.x * scaleX, y: pan.y * scaleY)
    if zoom == MirrorGeometry.minZoom {
      // Fit first: a view at zoom 1 stays fitted, even when the shapes
      // matched and zoom 1 was also the cover (§5.5).
      pan = .zero
    } else if let oldCover, zoom == oldCover {
      // Cover only from above fit.
      zoom = cover
      pan = MirrorGeometry.clampPan(
        scaled, limits: MirrorGeometry.panLimits(pane: next, fitted: fitted, zoom: cover))
    } else {
      let kept = MirrorGeometry.clampZoom(zoom, maxZoom: max)
      zoom = kept
      pan = kept == MirrorGeometry.minZoom
        ? .zero
        : MirrorGeometry.clampPan(
          scaled, limits: MirrorGeometry.panLimits(pane: next, fitted: fitted, zoom: kept))
    }
    sendViewportChange()
    // A pane change sends the Mac its new size and nothing else (§6).
    session.paneDidChange(next, fps: preferredFPS, localCursor: true)
  }

  private var preferredFPS: Int {
    if #available(iOS 15.0, *) {
      return (window?.screen.maximumFramesPerSecond ?? 60) > 60 ? 120 : 60
    }
    return 60
  }

  // MARK: - Touches

  private func point(_ touch: UITouch) -> MirrorGeometry.Point {
    let at = touch.location(in: self)
    return MirrorGeometry.Point(x: Double(at.x), y: Double(at.y))
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
    for touch in touches { activeTouches[touch] = touch.location(in: self) }
    switch activeTouches.count {
    case 1:
      strokeMode = .pointer
      strokeStart = Stroke(zoom: zoom, pan: pan)
    case 2:
      strokeMode = .none // decided on the first move
      strokeStart = Stroke(zoom: zoom, pan: pan)
      let pts = activeTouches.values.map { MirrorGeometry.Point(x: Double($0.x), y: Double($0.y)) }
      strokeSpacing = spacing(pts)
      strokeMidpoint = midpoint(pts)
      lastSpacing = strokeSpacing
      lastMidpoint = strokeMidpoint
    default:
      // Three fingers cancel the pinch and put the zoom back where the
      // stroke found it (§5.4).
      zoom = strokeStart.zoom
      pan = strokeStart.pan
      gesture = "idle"
      strokeMode = .none
      activeTouches.removeAll()
      sendViewportChange()
    }
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
    for touch in touches { activeTouches[touch] = touch.location(in: self) }
    guard activeTouches.count == 2 else {
      if strokeMode == .pointer, let touch = activeTouches.keys.first {
        sendPointerTouch(point(touch))
      }
      return
    }
    let pts = activeTouches.values.map { MirrorGeometry.Point(x: Double($0.x), y: Double($0.y)) }
    let spacingNow = spacing(pts)
    let midNow = midpoint(pts)
    if strokeMode == .none {
      let moved = hypot(midNow.x - strokeMidpoint.x, midNow.y - strokeMidpoint.y)
      let spread = abs(spacingNow - strokeSpacing)
      // Two fingers are a pinch when their spacing changes more than their
      // midpoint moves, and the Mac's scroll otherwise — decided once per
      // stroke (§4.4).
      strokeMode = spread > moved && pinchEnabled ? .pinch : .scroll
      if strokeMode == .pinch {
        gesture = "pinching"
        sendViewportChange()
      }
    }
    if strokeMode == .pinch, lastSpacing > 0 {
      let step = MirrorGeometry.pinchStep(
        zoom: zoom, pan: pan, pane: pane,
        fitted: picture.map { MirrorGeometry.fittedSize(pane: pane, picture: $0) } ?? .zero,
        maxZoom: maxZoom, from: lastMidpoint, to: midNow, factor: spacingNow / lastSpacing)
      zoom = step.zoom
      pan = step.pan
      sendViewportChange()
    } else if strokeMode == .scroll {
      sendScroll(from: lastMidpoint, to: midNow)
    }
    lastSpacing = spacingNow
    lastMidpoint = midNow
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
    for touch in touches { activeTouches.removeValue(forKey: touch) }
    liftTransition()
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
    for touch in touches { activeTouches.removeValue(forKey: touch) }
    liftTransition()
  }

  private func liftTransition() {
    if activeTouches.isEmpty {
      endStroke()
    } else if activeTouches.count == 1 {
      // The pinch or scroll is over; the finger left down is the Mac's again.
      endStroke()
      strokeMode = .pointer
      strokeStart = Stroke(zoom: zoom, pan: pan)
    }
  }

  private func endStroke() {
    defer { strokeMode = .none }
    guard strokeMode == .pinch else {
      if gesture != "idle" {
        gesture = "idle"
        sendViewportChange()
      }
      return
    }
    // Settle: below 1.02 to fit, 2% above the cover to the cover (§5.4).
    let settled = MirrorGeometry.settleZoom(zoom, coverZoom: coverZoom)
    zoom = settled
    if settled == MirrorGeometry.minZoom {
      pan = .zero
    } else if let picture {
      let fitted = MirrorGeometry.fittedSize(pane: pane, picture: picture)
      pan = MirrorGeometry.clampPan(
        pan, limits: MirrorGeometry.panLimits(pane: pane, fitted: fitted, zoom: settled))
    }
    gesture = "idle"
    sendViewportChange()
  }

  private func spacing(_ pts: [MirrorGeometry.Point]) -> Double {
    guard pts.count == 2 else { return 0 }
    return hypot(pts[1].x - pts[0].x, pts[1].y - pts[0].y)
  }

  private func midpoint(_ pts: [MirrorGeometry.Point]) -> MirrorGeometry.Point {
    guard pts.count == 2 else { return .zero }
    return MirrorGeometry.Point(x: (pts[0].x + pts[1].x) / 2, y: (pts[0].y + pts[1].y) / 2)
  }

  // MARK: - Input (mapped back through zoom and pan; the caller converts nothing)

  private func picturePixel(_ point: MirrorGeometry.Point) -> MirrorGeometry.Point? {
    guard let picture else { return nil }
    let fitted = MirrorGeometry.fittedSize(pane: pane, picture: picture)
    let drawnWidth = fitted.width * zoom
    let drawnHeight = fitted.height * zoom
    guard drawnWidth > 0, drawnHeight > 0 else { return nil }
    let left = pane.width / 2 - drawnWidth / 2 + pan.x
    let top = pane.height / 2 - drawnHeight / 2 + pan.y
    return MirrorGeometry.Point(
      x: (point.x - left) / drawnWidth * picture.width,
      y: (point.y - top) / drawnHeight * picture.height
    )
  }

  private func sendPointerTouch(_ point: MirrorGeometry.Point) {
    guard let pixel = picturePixel(point) else { return }
    let payload = try? JSONEncoder().encode(["x": pixel.x, "y": pixel.y])
    session.sendInput(payload)
  }

  private func sendScroll(from: MirrorGeometry.Point, to: MirrorGeometry.Point) {
    let payload = try? JSONEncoder().encode([
      "fromX": from.x, "fromY": from.y, "toX": to.x, "toY": to.y,
    ])
    session.sendInput(payload)
  }
}

/// One connection at a time, one mirror view attached to it at a time (§2).
final class MirrorSessionStore {
  static let shared = MirrorSessionStore()
  let session = MirrorSession()
  private init() {}
}
