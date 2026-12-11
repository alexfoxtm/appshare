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
  /**
   * The last drawable pane with its cover. A zero pane never forgets them:
   * when the pane becomes positive again the cover and the pan scale are
   * preserved the way section 5.5 says. Null until the first drawable pane.
   */
  private struct LastDrawable {
    var pane: MirrorGeometry.Size
    var cover: Double
  }
  private var lastDrawable: LastDrawable?
  private var activeTouches: [UITouch: CGPoint] = [:]
  private var strokeMode: StrokeMode = .none
  private var strokeStart = Stroke(zoom: MirrorGeometry.minZoom, pan: .zero)
  private var strokeSpacing: Double = 0
  private var strokeMidpoint: MirrorGeometry.Point = .zero
  private var lastMidpoint: MirrorGeometry.Point = .zero
  private var lastSpacing: Double = 0
  private var lastMoveEmit: UInt64 = 0
  private var holdTimer: Timer?
  private var holdFired = false
  private var downPoint = MirrorGeometry.Point.zero
  private var press = MirrorPress()
  private var scrollInFrame = false

  private enum StrokeMode { case none, pointer, pinch, scroll, cancelled }

  // MARK: - Live picture (W3, inactive)

  /// The real decoded-picture renderer, present only when the future live
  /// handoff attaches it. Nil in production today: the shared store still
  /// builds `UnavailableFrameDecoder` and no transport is assigned, so no
  /// production path constructs, attaches or drives a surface. The handoff
  /// (`MirrorLiveHandoff.make`) owns the decoder/surface/sink triple and
  /// the ACK sink; this view only hosts the surface layer. Hosting is
  /// independent of sink registration: attaching the view neither installs
  /// nor clears the ack sink, so bind-then-host and host-then-bind behave
  /// the same and hosting can never silently disable the ACK. Lifecycle
  /// teardown (admission/decoder/surface revoke) is the handoff owner's
  /// job; this view only unhosts. No old picture is accepted after revoke:
  /// the surface driver rejects non-current attachments and non-newer
  /// sequences, the ACK fires only from an actual layer assignment, and the
  /// commit revalidates the exact attachment token + nonce + grant +
  /// sequence on main.
  private var liveSurface: MirrorPictureSurface?
  private var liveGrant: MirrorPictureGrantTag?
  /// Registration of the shared session callbacks below. The last attacher
  /// owns them: an earlier view's detach never clears a later view's
  /// callbacks on the singleton session.
  private var callbackRegistration: UUID?
  private static var sessionCallbackOwner: UUID?

  /// Future wiring: host the live surface view. Not called by any
  /// production path today. Duplicate hosting of the same surface + grant
  /// is idempotent. Only removes a surface this view still actually hosts:
  /// a stale detach after a rehost moved the surface elsewhere removes
  /// nothing.
  func attachLiveSurface(_ surface: MirrorPictureSurface, grant: MirrorSession.PictureGrant) {
    let tag = MirrorPictureSurface.tag(grant)
    if liveSurface === surface, liveGrant == tag { return }
    if let old = liveSurface, old.superview == self {
      old.removeFromSuperview()
    }
    liveSurface = surface
    liveGrant = tag
    insertSubview(surface, at: 0)
    surface.frame = bounds
    surface.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    surface.redrain()
  }

  /// Future wiring: unhost the live surface view. Lifecycle teardown stays
  /// with the handoff owner; this only removes the layer this view still
  /// hosts. Not called by any production path today.
  func detachLiveSurface() {
    guard let surface = liveSurface else { return }
    liveSurface = nil
    liveGrant = nil
    if surface.superview == self {
      surface.removeFromSuperview()
    }
  }

  private var session: MirrorSession {
    // The view runs on the main thread; the session is main-actor confined.
    MainActor.assumeIsolated { MirrorSessionStore.shared.session }
  }

  private var coverZoom: Double {
    guard let picture else { return 1 }
    return MirrorGeometry.coverZoom(pane: pane, picture: picture)
  }

  private var ceilingZoom: Double { MirrorGeometry.maxZoom(coverZoom: coverZoom) }

  // MARK: - Attach

  func attach() {
    MainActor.assumeIsolated {
      // Registration only. Nothing is applied or emitted here: the pane can
      // still be 0×0, and a cover computed now would stick at 1 under the
      // fit-first rule. The first real layout delivers once, in order (High 6).
      // Last attacher owns the shared callbacks (singleton session): an
      // earlier view's detach never clears a later view's registration.
      let registration = UUID()
      callbackRegistration = registration
      Self.sessionCallbackOwner = registration
      session.onFirstFrame = { [weak self] id, size, target in
        guard let self else { return }
        guard pane.width > 0, pane.height > 0 else { return }
        self.applyFirstFrame(id: id, size: size, target: target)
      }
      session.onPictureSizeChanged = { [weak self] id, size in
        self?.applyPictureSizeChanged(id: id, size: size)
      }
      session.onShareEnded = { [weak self] in self?.clearPicture() }
      session.onCapturePointerRelease = { [weak self] in self?.capturePointerRelease() }
      // A re-attach with unchanged bounds runs no layout: consume here what
      // the layout pass would, emitting at most once.
      deliverForLayout(paneChanged: false)
      // Re-host the live surface after a window loss: the lifecycle owner
      // still owns the attachment, this view only re-provides the host. A
      // pending drain assigns the latest accepted image under the still
      // current attachment; the ACK still requires an eligible layer.
      if let surface = liveSurface {
        if surface.superview != self {
          insertSubview(surface, at: 0)
          surface.frame = bounds
          surface.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        }
        surface.redrain()
      }
    }
  }

  func detach() {
    MainActor.assumeIsolated {
      // Clear the shared callbacks only while this view still owns them: a
      // view superseded by a later attach leaves that registration alone.
      if Self.sessionCallbackOwner == callbackRegistration {
        session.onFirstFrame = nil
        session.onPictureSizeChanged = nil
        session.onShareEnded = nil
        session.onCapturePointerRelease = nil
        Self.sessionCallbackOwner = nil
      }
      callbackRegistration = nil
      // Window loss unhosts the live layer but keeps the lifecycle
      // attachment: teardown stays with the handoff owner, and the next
      // attach re-hosts the still-current surface above. Removal happens
      // only when this view is still the actual host, so a stale detach
      // after a rehost removes nothing.
      if let surface = liveSurface, surface.superview == self {
        surface.removeFromSuperview()
      }
    }
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    // A view put back in a window with no prop change never runs
    // OnViewDidUpdateProps again: attach when the window is not nil so the
    // session callbacks are registered again.
    if window == nil { detach() } else { attach() }
  }

  // MARK: - State

  private func applyFirstFrame(id: Int, size: MirrorGeometry.Size, target: ShareTarget) {
    MainActor.assumeIsolated {
      // Discarded when the share ended or was replaced while this callback was
      // queued, or when the view is not attached: the session no longer holds
      // this frame, or nobody can see it.
      guard session.lastFrame?.id == id else { return }
      guard window != nil else { return }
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
      lastDrawable = LastDrawable(pane: pane, cover: MirrorGeometry.coverZoom(pane: pane, picture: size))
      pan = .zero
      gesture = "idle"
      sendViewportChange()
      onPictureReady(["picture": ["width": size.width, "height": size.height]])
    }
  }

  /// A later frame of the same share changed size (§5.5): the current zoom
  /// and pan are kept under the new range. The new size is published with
  /// the viewport; readiness is not replayed.
  func applyPictureSizeChanged(id: Int, size: MirrorGeometry.Size) {
    MainActor.assumeIsolated {
      guard session.lastFrame?.id == id, let current = picture else { return }
      picture = size
      guard MirrorGeometry.isDrawable(pane: pane, picture: size) else {
        // No drawable pane: keep the zoom and the remembered pane untouched.
        // The next positive layout resolves under §5.5. Still announce.
        sendViewportChange()
        return
      }
      let oldCover = MirrorGeometry.isDrawable(pane: pane, picture: current)
        ? MirrorGeometry.coverZoom(pane: pane, picture: current)
        : lastDrawable?.cover
      let resolved = resolveGeometry(pane: pane, picture: size, oldCover: oldCover, oldPane: pane)
      zoom = resolved.zoom
      pan = resolved.pan
      lastDrawable = LastDrawable(pane: pane, cover: MirrorGeometry.coverZoom(pane: pane, picture: size))
      sendViewportChange()
    }
  }

  private func clearPicture() {
    // The release goes first: a stop or disconnect with a finger down sends
    // one leftUp at the cached point before the view clears.
    releasePointer(at: nil)
    picture = nil
    zoom = MirrorGeometry.minZoom
    pan = .zero
    gesture = "idle"
    activeTouches.removeAll()
    strokeMode = .none
    scrollInFrame = false
    cancelHoldTimer()
    cancelTrailingDelivery()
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

  /// Intermediate pinch moves go out at most 30 times a second (§4.4),
  /// with one trailing delivery of the latest state so the newest move is
  /// never dropped. Classification and settle events stay immediate. One
  /// clock for the elapsed test and the deadline: monotonic nanoseconds.
  private let pinchEmitInterval: UInt64 = 33_333_334
  private var trailingWork: DispatchWorkItem?

  private func sendViewportChangeThrottled() {
    let now = DispatchTime.now().uptimeNanoseconds
    if now >= lastMoveEmit + pinchEmitInterval {
      lastMoveEmit = now
      cancelTrailingDelivery()
      sendViewportChange()
      return
    }
    guard trailingWork == nil else { return }
    let work = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.trailingWork = nil
      self.lastMoveEmit = DispatchTime.now().uptimeNanoseconds
      self.sendViewportChange()
    }
    trailingWork = work
    DispatchQueue.main.asyncAfter(
      deadline: DispatchTime(uptimeNanoseconds: lastMoveEmit + pinchEmitInterval), execute: work)
  }

  private func cancelTrailingDelivery() {
    trailingWork?.cancel()
    trailingWork = nil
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
    let paneChanged = next != pane
    if paneChanged {
      updatePane(next)
    }
    deliverForLayout(paneChanged: paneChanged)
    if paneChanged {
      // A pane change sends the Mac its new size and nothing else (§6).
      MainActor.assumeIsolated {
        session.paneDidChange(next, fps: preferredFPS, localCursor: true)
      }
    }
  }

  /// §5.5 state update without emission: the layout pass emits exactly once
  /// below, after consuming any pending frame.
  private func updatePane(_ next: MirrorGeometry.Size) {
    let oldPane = pane
    // A collapsed old pane compares against the remembered cover, not a
    // cover computed on the zero pane — and the pan scales from the
    // remembered pane.
    let oldCover: Double? = {
      guard let picture else { return nil }
      guard MirrorGeometry.isDrawable(pane: oldPane, picture: picture) else { return lastDrawable?.cover }
      return MirrorGeometry.coverZoom(pane: oldPane, picture: picture)
    }()
    let scalePane: MirrorGeometry.Size = {
      guard oldPane.width > 0, oldPane.height > 0 else { return lastDrawable?.pane ?? oldPane }
      return oldPane
    }()
    pane = next
    guard let picture, MirrorGeometry.isDrawable(pane: next, picture: picture) else {
      // No drawable picture: keep the zoom and pan untouched.
      return
    }
    let resolved = resolveGeometry(pane: next, picture: picture, oldCover: oldCover, oldPane: scalePane)
    zoom = resolved.zoom
    pan = resolved.pan
    lastDrawable = LastDrawable(pane: next, cover: MirrorGeometry.coverZoom(pane: next, picture: picture))
  }

  /// One emission per layout pass. A pending current frame is consumed first
  /// (viewport, then the picture event); otherwise a single viewport goes
  /// out when the pane changed or the initial delivery is still due. An
  /// empty mount emits one empty viewport; the first real layout with a
  /// cached frame emits one ready viewport, then picture ready.
  private func deliverForLayout(paneChanged: Bool) {
    MainActor.assumeIsolated {
      if let last = session.lastFrame,
        last.id != appliedFrameId,
        MirrorGeometry.isDrawable(pane: pane, picture: last.size)
      {
        didDeliverInitial = true
        applyFirstFrame(id: last.id, size: last.size, target: last.target)
      } else if paneChanged || !didDeliverInitial {
        didDeliverInitial = true
        sendViewportChange()
      }
    }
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
    case 2 where strokeMode == .pinch || strokeMode == .scroll:
      // A finger came back down mid-stroke: re-baseline the spacing and
      // midpoint. The stroke stays classified; no new began event.
      rebaselineTwoFinger()
    case 2:
      // A second finger takes over: balance the pointer already sent, then
      // the stroke is undecided until the first move.
      releasePointer(at: nil)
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
    // System cancellation takes over: release what the press still holds.
    releasePointer(at: nil)
    for touch in touches { activeTouches.removeValue(forKey: touch) }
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
    } else if let picture {
      // A scroll sends only when its landing midpoint started on the
      // frame. A later re-baseline does not change this.
      let fraction = MirrorGeometry.frameFraction(
        point: strokeMidpoint, pane: pane, picture: picture, zoom: zoom, pan: pan)
      scrollInFrame = fraction.map(MirrorGeometry.isInsideFrame) ?? false
    } else {
      scrollInFrame = false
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
        releasePointer(at: at)
      }
      endStroke()
      return
    }
    // Otherwise the stroke stays classified until the last lift: no settle,
    // no reclassification, and no pointer for the finger left down. A scroll
    // is not a pointer; at 1.01 a one-finger lift must not reset zoom to 1.
  }

  /// Three fingers cancel the stroke, put the zoom back where it found it,
  /// and latch until every finger lifts (§5.4). Finger identities are
  /// retained: the latch holds with fingers still down, and the next lift
  /// never ends a stroke that is not over.
  private func cancelStroke() {
    releasePointer(at: nil)
    zoom = strokeStart.zoom
    pan = strokeStart.pan
    gesture = "idle"
    strokeMode = .cancelled
    scrollInFrame = false
    cancelHoldTimer()
    cancelTrailingDelivery()
    sendViewportChange()
  }

  private func endStroke() {
    let mode = strokeMode
    strokeMode = .none
    scrollInFrame = false
    cancelTrailingDelivery()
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

  // MARK: - Input (mapped back through zoom and pan, then normalized to
  // frame fractions; the caller converts nothing)

  private func beginPointer(at point: MirrorGeometry.Point) {
    releasePointer(at: nil)
    downPoint = point
    holdFired = false
    cancelHoldTimer()
    guard let picture,
      let frac = press.begin(MirrorGeometry.frameFraction(
        point: point, pane: pane, picture: picture, zoom: zoom, pan: pan))
    else { return }
    MainActor.assumeIsolated {
      session.sendInput(MirrorInput.pointer(action: "leftDown", x: frac.x, y: frac.y).payload())
    }
    holdTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
      guard let self, strokeMode == .pointer, press.isDown, !holdFired else { return }
      holdFired = true
      // Local only: the down stays held on the Mac; no wire message.
    }
  }

  private func movePointer(at point: MirrorGeometry.Point) {
    guard press.isDown, let picture else { return }
    let raw = MirrorGeometry.frameFraction(
      point: point, pane: pane, picture: picture, zoom: zoom, pan: pan)
    // Every move updates the cache, before the slop test: a nil conversion
    // sends nothing and keeps the cache.
    guard let frac = press.move(raw) else { return }
    guard hypot(point.x - downPoint.x, point.y - downPoint.y) > 8 || holdFired else { return }
    cancelHoldTimer()
    MainActor.assumeIsolated {
      session.sendInput(MirrorInput.pointer(action: "move", x: frac.x, y: frac.y).payload())
    }
  }

  /// The release: cancel the hold, then send `leftUp` with what the press
  /// returns — the clamped point, or the cached fraction when the point is
  /// nil. The only place the press is cleared, besides the connect flush
  /// below (which uses the same cached fraction and also clears).
  private func releasePointer(at point: MirrorGeometry.Point?) {
    cancelHoldTimer()
    let raw: MirrorGeometry.Point?
    if let point, let picture {
      raw = MirrorGeometry.frameFraction(
        point: point, pane: pane, picture: picture, zoom: zoom, pan: pan)
    } else {
      raw = nil
    }
    guard let frac = press.release(raw) else { return }
    MainActor.assumeIsolated {
      session.sendInput(MirrorInput.pointer(action: "leftUp", x: frac.x, y: frac.y).payload())
    }
  }

  /// Synchronously takes the held pointer's release, if any, as a wire
  /// payload. `connect` captures this together with the epoch bump, before
  /// any suspension, so an overlapping replacement cannot miss it. The press
  /// clears here; the matching release moment is the only other place.
  func capturePointerRelease() -> Data? {
    cancelHoldTimer()
    guard let frac = press.release(nil) else { return nil }
    return MirrorInput.pointer(action: "leftUp", x: frac.x, y: frac.y).payload()
  }

  private func sendScroll(from: MirrorGeometry.Point, to: MirrorGeometry.Point) {
    guard scrollInFrame, let picture else { return }
    guard
      let fromFrac = MirrorGeometry.frameFraction(
        point: from, pane: pane, picture: picture, zoom: zoom, pan: pan),
      let toFrac = MirrorGeometry.frameFraction(
        point: to, pane: pane, picture: picture, zoom: zoom, pan: pan)
    else { return }
    let scroll = MirrorGeometry.frameScroll(from: fromFrac, to: toFrac)
    MainActor.assumeIsolated {
      session.sendInput(MirrorInput.scroll(x: scroll.x, y: scroll.y, dx: scroll.dx, dy: scroll.dy).payload())
    }
  }

  private func cancelHoldTimer() {
    holdTimer?.invalidate()
    holdTimer = nil
  }
}

/// One connection at a time, one mirror view attached to it at a time (§2).
@MainActor
final class MirrorSessionStore {
  static let shared = MirrorSessionStore()
  let session = MirrorSession()
  private init() {}
}
