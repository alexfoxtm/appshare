import ExpoModulesCore
import UIKit

/// The native view that draws the picture and takes touches (§4.4). Its
/// bounds are the pane. The native side owns the pinch: JavaScript is not in
/// the gesture loop, it hears the result in `onViewportChange`.
///
/// Touches: one finger is the Mac's (tap, hold, drag). Two fingers are a
/// pinch when their spacing changes more than their midpoint moves, and the
/// Mac's scroll otherwise — decided once per stroke, and the stroke stays
/// classified until the last finger lifts. Three fingers cancel the pinch,
/// put the zoom back where the stroke found it, and stay latched until every
/// finger lifts. Every touch that goes to the Mac is mapped back through the
/// zoom and pan first.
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

  private var didDeliverInitial = false
  private var appliedFrameId = -1
  private var activeTouches: [UITouch: CGPoint] = [:]
  private var strokeMode: StrokeMode = .none
  private var strokeStart = Stroke(zoom: MirrorGeometry.minZoom, pan: .zero)
  private var strokeSpacing: Double = 0
  private var strokeMidpoint: MirrorGeometry.Point = .zero
  private var lastMidpoint: MirrorGeometry.Point = .zero
  private var lastSpacing: Double = 0
  private var lastMoveEmit: CFAbsoluteTime = 0
  private var holdTimer: Timer?
  private var holdFired = false
  private var downPoint = MirrorGeometry.Point.zero

  private enum StrokeMode { case none, pointer, pinch, scroll, cancelled }

  private var session: MirrorSession { MirrorSessionStore.shared.session }

  private var coverZoom: Double {
    guard let picture else { return 1 }
    return MirrorGeometry.coverZoom(pane: pane, picture: picture)
  }

  private var ceilingZoom: Double { MirrorGeometry.maxZoom(coverZoom: coverZoom) }

  // MARK: - Attach

  func attach() {
    // Registration only. Nothing is applied or emitted here: the pane can
    // still be 0×0, and a cover computed now would stick at 1 under the
    // fit-first rule. The first real layout delivers once, in order (High 6).
    session.onFirstFrame = { [weak self] id, size, target in
      guard let self else { return }
      guard pane.width > 0, pane.height > 0 else { return }
      self.applyFirstFrame(id: id, size: size, target: target)
    }
    session.onPictureSizeChanged = { [weak self] id, size in
      self?.applyPictureSizeChanged(id: id, size: size)
    }
    session.onShareEnded = { [weak self] in self?.clearPicture() }
  }

  func detach() {
    session.onFirstFrame = nil
    session.onPictureSizeChanged = nil
    session.onShareEnded = nil
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window == nil { detach() }
  }

  // MARK: - State

  private func applyFirstFrame(id: Int, size: MirrorGeometry.Size, target: ShareTarget) {
    // Discarded when the share ended or was replaced while this callback was
    // queued: the session no longer holds this frame.
    guard session.lastFrame?.id == id else { return }
    guard MirrorGeometry.isDrawable(pane: pane, picture: size) else { return }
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

  /// A later frame of the same share changed size (§5.5): the current zoom
  /// and pan are kept under the new range. The new size is published with
  /// the viewport; readiness is not replayed.
  func applyPictureSizeChanged(id: Int, size: MirrorGeometry.Size) {
    guard session.lastFrame?.id == id, picture != nil else { return }
    let resolved = resolveGeometry(pane: pane, picture: size, oldCover: coverZoom, oldPane: pane)
    picture = size
    zoom = resolved.zoom
    pan = resolved.pan
    sendViewportChange()
  }

  private func clearPicture() {
    picture = nil
    zoom = MirrorGeometry.minZoom
    pan = .zero
    gesture = "idle"
    activeTouches.removeAll()
    strokeMode = .none
    cancelHoldTimer()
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
    let ceiling = MirrorGeometry.maxZoom(coverZoom: cover)
    let clamped = MirrorGeometry.clampZoom(zoom, maxZoom: ceiling)
    let fitted = MirrorGeometry.fittedSize(pane: pane, picture: picture)
    let settledPan = clamped == MirrorGeometry.minZoom
      ? MirrorGeometry.Point.zero
      : MirrorGeometry.clampPan(
        pan, limits: MirrorGeometry.panLimits(pane: pane, fitted: fitted, zoom: clamped))
    let drawnWidth = fitted.width * clamped
    let drawnHeight = fitted.height * clamped
    let left = pane.width / 2 - drawnWidth / 2 + settledPan.x
    let top = pane.height / 2 - drawnHeight / 2 + settledPan.y
    let shownLeft = Swift.max(0, left)
    let shownTop = Swift.max(0, top)
    let shownRight = Swift.min(pane.width, left + drawnWidth)
    let shownBottom = Swift.min(pane.height, top + drawnHeight)
    return [
      "pictureReady": true, "zoom": clamped, "minZoom": 1,
      "coverZoom": cover, "maxZoom": ceiling, "canZoom": true,
      "pan": ["x": settledPan.x, "y": settledPan.y],
      "pane": ["width": pane.width, "height": pane.height],
      "picture": ["width": picture.width, "height": picture.height],
      "fitted": ["width": fitted.width, "height": fitted.height],
      "visible": [
        "x": Swift.min(1, Swift.max(0, (shownLeft - left) / drawnWidth)),
        "y": Swift.min(1, Swift.max(0, (shownTop - top) / drawnHeight)),
        "width": Swift.min(1, Swift.max(0, (shownRight - shownLeft) / drawnWidth)),
        "height": Swift.min(1, Swift.max(0, (shownBottom - shownTop) / drawnHeight)),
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

  /// Intermediate pinch moves go out at most 30 times a second (§4.4).
  /// Classification and settle events stay immediate.
  private func sendViewportChangeThrottled() {
    let now = CFAbsoluteTimeGetCurrent()
    guard now - lastMoveEmit >= 1.0 / 30.0 else { return }
    lastMoveEmit = now
    sendViewportChange()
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
    let ceiling = MirrorGeometry.maxZoom(coverZoom: coverZoom)
    let next = MirrorGeometry.clampZoom(zoom, maxZoom: ceiling)
    if next == MirrorGeometry.minZoom {
      self.zoom = next
      pan = .zero
    } else {
      let fitted = MirrorGeometry.fittedSize(pane: pane, picture: picture)
      let at = anchor ?? MirrorGeometry.Point(x: pane.width / 2, y: pane.height / 2)
      // A set about an anchor is a pinch whose midpoint never moved (§5.4).
      let step = MirrorGeometry.pinchStep(
        zoom: self.zoom, pan: pan, pane: pane, fitted: fitted, maxZoom: ceiling,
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
    maybeDeliverInitial()
  }

  /// The initial delivery, once and in order: the viewport, then the picture
  /// event when a frame of the current share is already drawn — with no new
  /// frame needed. Waits for real bounds: a cached frame applied to a 0×0
  /// pane would compute a cover of 1, and the fit-first rule would keep it.
  private func maybeDeliverInitial() {
    guard !didDeliverInitial else { return }
    guard pane.width > 0, pane.height > 0 else { return }
    didDeliverInitial = true
    if let last = session.lastFrame, last.id != appliedFrameId {
      applyFirstFrame(id: last.id, size: last.size, target: last.target)
    } else {
      sendViewportChange()
    }
  }

  private func paneDidChange(_ next: MirrorGeometry.Size) {
    let oldCover = picture.map { MirrorGeometry.coverZoom(pane: pane, picture: $0) }
    let oldPane = pane
    pane = next
    guard let picture, MirrorGeometry.isDrawable(pane: next, picture: picture) else {
      // No drawable picture: keep the zoom and pan untouched. A pane change
      // still goes out when connected (§6); the composer drops empty panes.
      if picture == nil {
        session.paneDidChange(next, fps: preferredFPS, localCursor: true)
      }
      sendViewportChange()
      return
    }
    let resolved = resolveGeometry(pane: next, picture: picture, oldCover: oldCover, oldPane: oldPane)
    zoom = resolved.zoom
    pan = resolved.pan
    sendViewportChange()
    // A pane change sends the Mac its new size and nothing else (§6).
    session.paneDidChange(next, fps: preferredFPS, localCursor: true)
  }

  /// §5.5 for a new pane, a new picture, or both. Fit first: a view at zoom
  /// 1 stays fitted, even when the shapes matched and zoom 1 was also the
  /// cover. Cover only from above fit. Anything else keeps its value, held
  /// to the new range. The pan scales with the pane and is held to the new
  /// limits.
  private func resolveGeometry(
    pane: MirrorGeometry.Size, picture: MirrorGeometry.Size,
    oldCover: Double?, oldPane: MirrorGeometry.Size
  ) -> (zoom: Double, pan: MirrorGeometry.Point) {
    let cover = MirrorGeometry.coverZoom(pane: pane, picture: picture)
    let ceiling = MirrorGeometry.maxZoom(coverZoom: cover)
    let fitted = MirrorGeometry.fittedSize(pane: pane, picture: picture)
    let scaleX = oldPane.width > 0 ? pane.width / oldPane.width : 1
    let scaleY = oldPane.height > 0 ? pane.height / oldPane.height : 1
    let scaled = MirrorGeometry.Point(x: pan.x * scaleX, y: pan.y * scaleY)
    if zoom == MirrorGeometry.minZoom {
      return (MirrorGeometry.minZoom, .zero)
    }
    if let oldCover, zoom == oldCover {
      return (cover, MirrorGeometry.clampPan(
        scaled, limits: MirrorGeometry.panLimits(pane: pane, fitted: fitted, zoom: cover)))
    }
    let kept = MirrorGeometry.clampZoom(zoom, maxZoom: ceiling)
    if kept == MirrorGeometry.minZoom {
      return (kept, .zero)
    }
    return (kept, MirrorGeometry.clampPan(
      scaled, limits: MirrorGeometry.panLimits(pane: pane, fitted: fitted, zoom: kept)))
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
    if strokeMode == .cancelled {
      // Latched: new fingers are tracked but ignored until every finger lifts.
      for touch in touches { activeTouches[touch] = touch.location(in: self) }
      return
    }
    for touch in touches { activeTouches[touch] = touch.location(in: self) }
    switch activeTouches.count {
    case 1:
      strokeMode = .pointer
      strokeStart = Stroke(zoom: zoom, pan: pan)
      if let touch = touches.first {
        beginPointer(at: point(touch))
      }
    case 2 where strokeMode == .pinch:
      // The second finger came back down mid-pinch: re-baseline the spacing
      // and midpoint. The stroke stays classified; no new began event.
      rebaselineTwoFinger()
    case 2:
      strokeMode = .none // decided on the first move
      strokeStart = Stroke(zoom: zoom, pan: pan)
      rebaselineTwoFinger()
    default:
      cancelStroke()
    }
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
    for touch in touches { activeTouches[touch] = touch.location(in: self) }
    switch (activeTouches.count, strokeMode) {
    case (2, .none):
      // Classify, then apply the first step from the landing baseline so the
      // classifying move already zooms.
      if classifyTwoFinger() == .pinch, strokeSpacing > 0 {
        let pts = activeTouches.values.map { MirrorGeometry.Point(x: Double($0.x), y: Double($0.y)) }
        let spacingNow = spacing(pts)
        let midNow = midpoint(pts)
        applyPinchStep(from: strokeMidpoint, to: midNow, factor: spacingNow / strokeSpacing)
        lastSpacing = spacingNow
        lastMidpoint = midNow
      }
    case (2, .pinch):
      applyTwoFingerMove()
    case (2, .scroll):
      sendTwoFingerScroll()
    case (1, .pointer):
      if let touch = activeTouches.keys.first {
        movePointer(at: point(touch))
      }
    default:
      // .cancelled, or the single finger of a stroke that stays classified
      // as a pinch: ignored until the second finger returns or lifts.
      break
    }
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
    let lifted = touches.first.map { point($0) }
    for touch in touches { activeTouches.removeValue(forKey: touch) }
    liftTransition(lifted: lifted)
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
    for touch in touches { activeTouches.removeValue(forKey: touch) }
    // A system cancel sends no up: the stroke ends without landing a tap.
    liftTransition(lifted: nil)
  }

  private func rebaselineTwoFinger() {
    let pts = activeTouches.values.map { MirrorGeometry.Point(x: Double($0.x), y: Double($0.y)) }
    strokeSpacing = spacing(pts)
    strokeMidpoint = midpoint(pts)
    lastSpacing = strokeSpacing
    lastMidpoint = strokeMidpoint
  }

  private func classifyTwoFinger() -> StrokeMode {
    let pts = activeTouches.values.map { MirrorGeometry.Point(x: Double($0.x), y: Double($0.y)) }
    let spacingNow = spacing(pts)
    let midNow = midpoint(pts)
    let moved = hypot(midNow.x - strokeMidpoint.x, midNow.y - strokeMidpoint.y)
    let spread = abs(spacingNow - strokeSpacing)
    // Two fingers are a pinch when their spacing changes more than their
    // midpoint moves, and the Mac's scroll otherwise — decided once per
    // stroke (§4.4).
    strokeMode = spread > moved && pinchEnabled ? .pinch : .scroll
    lastSpacing = spacingNow
    lastMidpoint = midNow
    if strokeMode == .pinch {
      gesture = "pinching"
      sendViewportChange()
    }
    return strokeMode
  }

  private func applyPinchStep(from: MirrorGeometry.Point, to: MirrorGeometry.Point, factor: Double) {
    let step = MirrorGeometry.pinchStep(
      zoom: zoom, pan: pan, pane: pane,
      fitted: picture.map { MirrorGeometry.fittedSize(pane: pane, picture: $0) } ?? .zero,
      maxZoom: ceilingZoom, from: from, to: to, factor: factor)
    zoom = step.zoom
    pan = step.pan
    sendViewportChangeThrottled()
  }

  private func applyTwoFingerMove() {
    guard strokeMode == .pinch, lastSpacing > 0 else { return }
    let pts = activeTouches.values.map { MirrorGeometry.Point(x: Double($0.x), y: Double($0.y)) }
    let spacingNow = spacing(pts)
    let midNow = midpoint(pts)
    applyPinchStep(from: lastMidpoint, to: midNow, factor: spacingNow / lastSpacing)
    lastSpacing = spacingNow
    lastMidpoint = midNow
  }

  private func sendTwoFingerScroll() {
    let pts = activeTouches.values.map { MirrorGeometry.Point(x: Double($0.x), y: Double($0.y)) }
    let spacingNow = spacing(pts)
    let midNow = midpoint(pts)
    sendScroll(from: lastMidpoint, to: midNow)
    lastSpacing = spacingNow
    lastMidpoint = midNow
  }

  private func liftTransition(lifted: MirrorGeometry.Point?) {
    if activeTouches.isEmpty {
      if strokeMode == .pointer, let at = lifted {
        // The last finger lifted: a tap is down + up with no drag, so a
        // stationary tap sends input.
        endPointer(at: at)
      }
      endStroke()
      return
    }
    if activeTouches.count == 1 {
      switch strokeMode {
      case .pinch:
        // The stroke stays classified until the last finger lifts, then
        // settles once. No reset here: at 1.01 a one-finger lift must not
        // return the zoom to 1.
        break
      case .scroll, .none:
        endStroke()
        strokeMode = .pointer
        strokeStart = Stroke(zoom: zoom, pan: pan)
        if let touch = activeTouches.keys.first {
          beginPointer(at: point(touch))
        }
      case .pointer, .cancelled:
        break
      }
    }
  }

  /// Three fingers cancel the pinch, put the zoom back where the stroke
  /// found it, and latch until every finger lifts (§5.4).
  private func cancelStroke() {
    zoom = strokeStart.zoom
    pan = strokeStart.pan
    gesture = "idle"
    strokeMode = .cancelled
    activeTouches.removeAll()
    cancelHoldTimer()
    sendViewportChange()
  }

  private func endStroke() {
    let mode = strokeMode
    strokeMode = .none
    guard mode == .pinch else {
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

  /// Positions in picture pixels per dp: the inverse picture transform for
  /// position-free deltas such as scroll.
  private func picturePerPoint() -> Double? {
    guard let picture else { return nil }
    let fit = MirrorGeometry.fitScale(pane: pane, picture: picture)
    guard fit > 0, zoom > 0 else { return nil }
    return 1 / (fit * zoom)
  }

  private func beginPointer(at point: MirrorGeometry.Point) {
    downPoint = point
    holdFired = false
    cancelHoldTimer()
    guard let pixel = picturePixel(point) else { return }
    session.sendInput(MirrorInput.pointer(phase: "down", x: pixel.x, y: pixel.y).payload())
    holdTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
      guard let self, strokeMode == .pointer, !holdFired else { return }
      holdFired = true
      if let pixel = self.picturePixel(point) {
        self.session.sendInput(MirrorInput.pointer(phase: "hold", x: pixel.x, y: pixel.y).payload())
      }
    }
  }

  private func movePointer(at point: MirrorGeometry.Point) {
    guard
      hypot(point.x - downPoint.x, point.y - downPoint.y) > 8 || holdFired
    else { return }
    cancelHoldTimer()
    guard let pixel = picturePixel(point) else { return }
    session.sendInput(MirrorInput.pointer(phase: "drag", x: pixel.x, y: pixel.y).payload())
  }

  private func endPointer(at point: MirrorGeometry.Point) {
    cancelHoldTimer()
    if let pixel = picturePixel(point) {
      session.sendInput(MirrorInput.pointer(phase: "up", x: pixel.x, y: pixel.y).payload())
    }
  }

  private func sendScroll(from: MirrorGeometry.Point, to: MirrorGeometry.Point) {
    guard let scale = picturePerPoint() else { return }
    session.sendInput(MirrorInput.scroll(
      dx: (to.x - from.x) * scale, dy: (to.y - from.y) * scale).payload())
  }

  private func cancelHoldTimer() {
    holdTimer?.invalidate()
    holdTimer = nil
  }
}

/// One connection at a time, one mirror view attached to it at a time (§2).
final class MirrorSessionStore {
  static let shared = MirrorSessionStore()
  let session = MirrorSession()
  private init() {}
}
