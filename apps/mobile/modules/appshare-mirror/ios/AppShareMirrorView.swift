import ExpoModulesCore
import UIKit
import UniformTypeIdentifiers

/// The native view that draws the picture and takes touches (§4.4). Its
/// bounds are the pane. The native side owns the pinch: JavaScript is not in
/// the gesture loop, it hears the result in `onViewportChange`.
///
/// Touches: one finger is the Mac's (tap, hold, drag). Two fingers are a
/// pinch when their spacing changes, and the Mac's scroll when their midpoint
/// moves — decided once per stroke, and a sample that does not clearly say
/// which waits instead of locking the wrong one. The stroke stays classified
/// until the last finger lifts. Three fingers cancel the pinch, put the zoom
/// back where the stroke found it, and stay latched until every finger lifts.
/// Every touch that goes to the Mac is mapped back through the zoom and pan
/// first.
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
  let onTakeControl = EventDispatcher()
  let onNotice = EventDispatcher()
  /// The Select text still opened or closed: true takes the key strip away
  /// while nothing may reach the Mac.
  let onTextSelectionChange = EventDispatcher()
  /// Files dropped on the picture: the owner of the send run they were copied
  /// into, and how many were kept or refused (see MirrorDropReceiver).
  let onDropFiles = EventDispatcher()

  var startAt: String = "fit" {
    didSet { if startAt != "fit" && startAt != "cover" && startAt != "auto" { startAt = "fit" } }
  }
  var pinchEnabled = true
  // Only a new prop batch may publish choices. Layout and rehosting can
  // reuse the pane across a reconnect, but never the previous epoch's caps.
  private var rateOwner: Int?
  private var edgeOwner: Int?
  private var preferencesChanged = false
  var maxFrameRate: Int? {
    didSet {
      rateOwner = session.ownerEpoch
      preferencesChanged = true
    }
  }
  var maxStreamLongEdge: Int? {
    didSet {
      edgeOwner = session.ownerEpoch
      preferencesChanged = true
    }
  }
  private var matchSizeOwner: Int?
  private var matchSizeChanged = false
  /// The resting picture slot from JS. It sizes a fresh Match display only;
  /// the live pane still sizes input.
  var matchRequestSize: MirrorGeometry.Size? {
    didSet {
      matchSizeOwner = session.ownerEpoch
      matchSizeChanged = true
    }
  }

  private var pane = MirrorGeometry.Size.zero
  private var picture: MirrorGeometry.Size?
  private var target: ShareTarget = .screen
  private var zoom = MirrorGeometry.minZoom
  private var pan = MirrorGeometry.Point.zero
  /// The base scale is a mode, never a reading of the zoom: Fit draws at the
  /// whole frame, Fill at the cover. A pinch freezes it for the stroke and
  /// never toggles it; only the switch (fit/fill), a new share and a resize
  /// move it, and every move re-derives the limits.
  private var base = MirrorBaseScale.fit
  private var gesture = "idle"
  /// The running animated command: a new command or a touch drops it and
  /// keeps the frame it had reached.
  private var zoomAnimation: MirrorZoomAnimation?
  private var zoomAnimationLink: CADisplayLink?
  private var zoomAnimationStart: CFTimeInterval?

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
  /// The scroll stroke's previous sample; the pinch keeps its own in `pinch`.
  private var lastSpacing: Double = 0
  /// The classified pinch's arithmetic; nil outside one.
  private var pinch: MirrorPinchStroke?
  /// Double-tap state: the second of two quick, close taps resets to Fit.
  private var doubleTap = MirrorDoubleTap()
  /// The two-finger classification of the current stroke; nil outside one.
  private var twoFinger: MirrorTwoFingerGesture?
  /// The JS event cadence only: the native transform is never behind it.
  private let emitCadence = MirrorEmitCadence()
  /// The one keyframe ask after a pinch settles sharper than fit.
  private let liftAsk = MirrorLiftAsk()
  private var liftAskWork: DispatchWorkItem?
  private var holdTimer: Timer?
  private var holdFired = false
  private var downPoint = MirrorGeometry.Point.zero
  private var press = MirrorPress()
  private var scrollInFrame = false

  // Touchpad mode (relative pointer): the pure interpreter owns the cursor
  // and the button bookkeeping; this view owns the hold timer and the lease.
  // Local aim feedback follows the finger without waiting for a captured Mac frame.
  private lazy var aim: CALayer = {
    let mark = CALayer()
    mark.bounds = CGRect(x: 0, y: 0, width: 20, height: 20)
    mark.cornerRadius = 10
    mark.borderWidth = 2
    mark.borderColor = UIColor.white.cgColor
    mark.shadowColor = UIColor.black.cgColor
    mark.shadowOpacity = 0.9
    mark.shadowRadius = 2
    mark.shadowOffset = .zero
    mark.shadowPath = UIBezierPath(ovalIn: mark.bounds).cgPath
    mark.opacity = 0
    mark.zPosition = 1
    layer.addSublayer(mark)
    return mark
  }()
  private var aimVisible = false

  // Touch feedback over the picture: the marks Android draws, on a canvas
  // that never takes a touch. Its frame is the drawn picture rectangle.
  private lazy var touchFeedback: MirrorTouchFeedbackLayer = {
    let feedback = MirrorTouchFeedbackLayer()
    layer.addSublayer(feedback)
    return feedback
  }()
  private var touchFeedbackFrame = CGRect.zero

  private func showAim(_ fraction: MirrorGeometry.Point) {
    guard let picture, MirrorGeometry.isDrawable(pane: pane, picture: picture) else { return }
    let rect = pictureDrawing(picture).rect
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    aim.removeAnimation(forKey: "dismiss")
    aim.position = CGPoint(x: rect.x + fraction.x * rect.width, y: rect.y + fraction.y * rect.height)
    aim.opacity = 1
    aimVisible = true
    CATransaction.commit()
  }

  private func hideAim(immediate: Bool = false) {
    guard aimVisible else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    aim.opacity = 0
    aim.removeAnimation(forKey: "dismiss")
    if !immediate && !UIAccessibility.isReduceMotionEnabled {
      let fade = CABasicAnimation(keyPath: "opacity")
      fade.fromValue = 1
      fade.toValue = 0
      fade.duration = 0.24
      aim.add(fade, forKey: "dismiss")
    }
    aimVisible = false
    CATransaction.commit()
  }

  private var trackpad = MirrorTrackpadInterpreter()
  private var trackpadActive = false
  private var trackpadLease: MirrorControlStroke?
  private var trackpadHold: Timer?

  // Mac-approved control (331). A possible tap is buffered until lift, drag
  // slop or hold; nothing is sent before it commits. Two fingers before the
  // commit cancel it with zero packets. Local pan/zoom stay available.
  private var pendingFraction: MirrorGeometry.Point?
  private var strokeLease: MirrorControlStroke?
  private var pendingStroke: MirrorControlStroke?
  private var twoFingerLease: MirrorControlStroke?
  private var scrollRemote = false
  private var panAnchor: MirrorGeometry.Point?
  /**
   * A drag pans while the picture is cropped: the down is held as a
   * candidate click, and moving past the slop turns it into a pan instead of
   * committing the press. A hold still commits, so dragging on the Mac stays
   * reachable. Cleared by that commit, a pan, a lift or a teardown.
   */
  private var panCandidate: MirrorGeometry.Point?
  private var mayControlStroke = false
  private var twoFingerTap: MirrorGeometry.Point?
  private var keyboardBridge: MirrorKeyboardBridge?
  private var keyboardStroke: MirrorControlStroke?
  private var keyboardGeneration: UInt64 = 0
  private var keyEdges = MirrorKeyEdges()

  private enum StrokeMode { case none, pointer, pinch, scroll, cancelled }

  /// UIKit exposes no scaled touch slop. 8 pt is what the pointer path already
  /// used for its drag test, and it matches Android's one slop (8 dp).
  private static let touchSlop = 8.0

  private weak var liveSurface: MirrorPictureSurface?
  private weak var liveSession: MirrorSession?
  private var callbackRegistration: UUID?
  /// The owner epoch the Select text still began under: a later control
  /// change under another owner is an owner change, not a control change.
  private var textSelectionOwner: Int?
  /// The last placement sent to the surface: a repeated sample is a no-op.
  private var placement = MirrorGeometry.PicturePlacement()
  /// This window's screen rate: the scene's screen can change without a layout
  /// pass (Stage Manager moves a window between displays), so it is watched.
  private var screenObservation: NSKeyValueObservation?
  private var screenRateTimer: Timer?
  private var lastDisplayFPS: Int?

  func prepareLiveHost(_ surface: MirrorPictureSurface, session: MirrorSession) {
    if liveSession !== session { detach() }
    // A host call is a fresh presentation of this surface: another view may
    // have placed the picture since this one last did, so start the gate over.
    placement = MirrorGeometry.PicturePlacement()
    // Marks belong to the picture that was on screen, not a reused pane.
    touchFeedback.clear()
    liveSurface = surface
    liveSession = session
    // The surface ends the still on its own too (background, unhost): its
    // end is what takes the key strip away in JavaScript.
    surface.onTextSelectionEnd = { [weak self] in
      self?.onTextSelectionChange(["selecting": false])
    }
    attach()
  }

  private var session: MirrorSession {
    MainActor.assumeIsolated { liveSession ?? MirrorSessionStore.shared.session }
  }

  @MainActor
  private var canAttachToSession: Bool {
    if liveSession == nil, MirrorSessionStore.shared.home != nil { return false }
    let host = session.liveViewHost
    return (host == nil || host === self) && liveSurface?.isIntendedHost(self) != false
  }

  private var coverZoom: Double {
    guard let picture else { return 1 }
    return MirrorGeometry.coverZoom(pane: pane, picture: picture)
  }

  private var ceilingZoom: Double { MirrorGeometry.maxZoom(coverZoom: coverZoom) }

  /// The drawing's floor: gesture zoom 1 for Fit, the cover for Fill. A Fill
  /// drawing never drops under the cover - not from a pinch, a command or a
  /// resize - so it can never report fit.
  private var baseFloor: Double {
    base == MirrorBaseScale.fill ? coverZoom : MirrorGeometry.minZoom
  }

  // MARK: - Attach

  func attach() {
    MainActor.assumeIsolated {
      guard canAttachToSession else { return }
      watchScreenRate()
      // Two contacts must both reach this view so a second finger can
      // cancel a pending tap instead of being swallowed by UIKit.
      isMultipleTouchEnabled = true
      installHardwareInput()
      installDropInteraction()
      // A presentation is the mounted view lifetime, not one props update:
      // keep the registration while this view still owns it.
      let registration: UUID
      if let existing = callbackRegistration, session.viewCallbackOwner == existing {
        registration = existing
      } else {
        registration = UUID()
        callbackRegistration = registration
        session.viewCallbackOwner = registration
      }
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
      session.onCursorShapeChanged = { [weak self] in self?.cursorShapeChanged() }
      session.canPresentControl = { [weak self, weak session] in
        guard let self, let session, self.callbackRegistration == registration,
          session.viewCallbackOwner == registration, session.liveViewHost === self,
          let surface = self.liveSurface else { return false }
        return surface.canAcceptControl(for: self)
      }
      session.onControlChanged = { [weak self] in self?.controlChanged() }
      cursorShapeChanged()
      if liveSurface != nil {
        syncPane(publishForHost: true)
      } else {
        deliverForLayout(paneChanged: false)
      }
      liveSurface?.reevaluateReady()
    }
  }

  func detach() {
    MainActor.assumeIsolated {
      stopScreenRateWatch()
      // Whatever this view still holds dies with it: the gesture, the hold
      // timer, the trailing delivery and the keyboard. A committed press is
      // balanced once; nothing new is sent.
      let registration = callbackRegistration
      let owned = registration != nil && session.viewCallbackOwner == registration
      endTextSelection(.left)
      mayControlStroke = false
      discardGesture(balancePress: true)
      cancelLiftAsk()
      activeTouches.removeAll()
      strokeMode = .none
      trackpad = MirrorTrackpadInterpreter()
      if owned {
        hideKeyboard()
        // Clear the shared callbacks only while this view still owns them: a
        // view superseded by a later attach leaves that registration alone.
        session.onFirstFrame = nil
        session.onPictureSizeChanged = nil
        session.onShareEnded = nil
        session.onCapturePointerRelease = nil
        session.onCursorShapeChanged = nil
        session.onControlChanged = nil
        session.canPresentControl = nil
        session.controlViewDetached(registration)
        session.viewCallbackOwner = nil
      } else {
        // A superseded view drops only its own keyboard and stroke; the live
        // presentation's keyboard generation is not its to retire.
        discardKeyboard()
      }
      macCursor = nil
      hoverAt = nil
      hideMacCursor()
      pointerInteraction.invalidate()
      callbackRegistration = nil
    }
  }

  /// Follow this window's screen. A scene moved between screens has no public
  /// notification, so the scene's screen is observed and checked once a
  /// second; only an actual rate change reaches the Mac (#209).
  @MainActor
  private func watchScreenRate() {
    screenObservation = nil
    if let scene = window?.windowScene {
      screenObservation = scene.observe(\.screen, options: [.new]) { [weak self] _, _ in
        DispatchQueue.main.async { MainActor.assumeIsolated { self?.screenRateChanged() } }
      }
    }
    if screenRateTimer == nil {
      let timer = Timer(timeInterval: 1, repeats: true) { [weak self] timer in
        guard let self else { timer.invalidate(); return }
        MainActor.assumeIsolated { self.screenRateChanged() }
      }
      RunLoop.main.add(timer, forMode: .common)
      screenRateTimer = timer
    }
    screenRateChanged()
  }

  @MainActor
  private func stopScreenRateWatch() {
    screenObservation = nil
    screenRateTimer?.invalidate()
    screenRateTimer = nil
    lastDisplayFPS = nil
  }

  @MainActor
  private func screenRateChanged() {
    guard window != nil else { return }
    let next = MirrorScreenRate.maximum(of: window)
    guard next != lastDisplayFPS else { return }
    lastDisplayFPS = next
    session.displayFPSDidChange(next)
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    MainActor.assumeIsolated {
      if let home = MirrorSessionStore.shared.home {
        home.windowChanged(for: self)
      } else if window == nil {
        detach()
      } else {
        attach()
      }
    }
  }

  // MARK: - State

  private func applyFirstFrame(id: Int, size: MirrorGeometry.Size, target: ShareTarget) {
    MainActor.assumeIsolated {
      // A new share is a new picture: a still of the old one ends now.
      endTextSelection(target == .window ? .windowChanged : .displayChanged)
      // Discarded when the share ended or was replaced while this callback was
      // queued, or when the view is not attached: the session no longer holds
      // this frame, or nobody can see it.
      guard session.lastFrame?.id == id else { return }
      guard window != nil else { return }
      guard MirrorGeometry.isDrawable(pane: pane, picture: size) else { return }
      // A new share replaces the drawing: nothing buffered for the old one
      // may survive into it.
      discardGesture(balancePress: true)
      cancelLiftAsk()
      trackpad = MirrorTrackpadInterpreter()
      appliedFrameId = id
      self.picture = size
      self.target = target
      // A window share always starts at fit and ignores `startAt`; a screen
      // share starts at `startAt`. Read once here, never on rotation (§5.5).
      let cover = MirrorGeometry.coverZoom(pane: pane, picture: size)
      if target == .window || startAt == "fit"
        || (startAt == "auto" && cover > MirrorGeometry.autoFillMaxCover) {
        base = MirrorBaseScale.fit
        zoom = MirrorGeometry.minZoom
      } else {
        base = MirrorBaseScale.fill
        zoom = cover
      }
      lastDrawable = LastDrawable(pane: pane, cover: cover)
      pan = .zero
      gesture = "idle"
      sendViewportChange()
      onPictureReady(["picture": ["width": size.width, "height": size.height]])
      listenForKeys()
    }
  }

  /// A later frame of the same share changed size (§5.5): the current zoom
  /// and pan are kept under the new range. The new size is published with
  /// the viewport; readiness is not replayed. Any buffered touch belonged to
  /// the old rectangle and is invalidated.
  func applyPictureSizeChanged(id: Int, size: MirrorGeometry.Size) {
    MainActor.assumeIsolated {
      // The picture the still froze no longer has this shape: it ends before
      // the new geometry is applied.
      endTextSelection(target == .window ? .windowChanged : .displayChanged)
      guard session.lastFrame?.id == id, appliedFrameId == id, let current = picture else { return }
      picture = size
      guard MirrorGeometry.isDrawable(pane: pane, picture: size) else {
        // No drawable pane: keep the zoom and the remembered pane untouched.
        // The next positive layout resolves under §5.5. Still announce.
        if !activeTouches.isEmpty { cancelLiveStroke() } else { sendViewportChange() }
        return
      }
      let oldCover = MirrorGeometry.isDrawable(pane: pane, picture: current)
        ? MirrorGeometry.coverZoom(pane: pane, picture: current)
        : lastDrawable?.cover
      updateViewportGeometry(pane: pane, picture: size, oldCover: oldCover, oldPane: pane)
      if !activeTouches.isEmpty {
        cancelLiveStroke()
      } else {
        sendViewportChange()
      }
    }
  }

  private func clearPicture() {
    // The release goes first: a stop or disconnect with a finger down sends
    // one leftUp at the cached point before the view clears.
    endTextSelection(.shareEnded)
    discardGesture(balancePress: true)
    cancelLiftAsk()
    hideKeyboard()
    activeTouches.removeAll()
    strokeMode = .none
    pinch = nil
    trackpad = MirrorTrackpadInterpreter()
    picture = nil
    appliedFrameId = -1
    lastDrawable = nil
    zoom = MirrorGeometry.minZoom
    base = MirrorBaseScale.fit
    pan = .zero
    gesture = "idle"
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
    let drawing = pictureDrawing(picture)
    let (cover, ceiling, clamped, fitted, settledPan, rect, covering) = drawing
    let (left, top, drawnWidth, drawnHeight) = (rect.x, rect.y, rect.width, rect.height)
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
      // The mode, held to the cover: a Fill below the cover (an animated one
      // a touch stopped) is not covering yet. A Fit pinch may pass the cover
      // and still read Fit. The tie at zoom 1 reads Fit either way.
      "isCover": covering,
      // No threshold in it: the pan limits at zoom 1 are zero on both axes,
      // so `zoom > 1` covers every moved picture too (§4.4).
      "fitAvailable": clamped > MirrorGeometry.minZoom,
      "gesture": gesture,
    ]
  }

  private func pictureDrawing(_ picture: MirrorGeometry.Size) -> (
    cover: Double, ceiling: Double, zoom: Double, fitted: MirrorGeometry.Size,
    pan: MirrorGeometry.Point, rect: MirrorGeometry.Rect, covering: Bool
  ) {
    let cover = MirrorGeometry.coverZoom(pane: pane, picture: picture)
    let ceiling = MirrorGeometry.maxZoom(coverZoom: cover)
    let clamped = MirrorGeometry.clampZoom(zoom, maxZoom: ceiling)
    let fitted = MirrorGeometry.fittedSize(pane: pane, picture: picture)
    let settledPan = clamped == MirrorGeometry.minZoom
      ? MirrorGeometry.Point.zero
      : MirrorGeometry.clampPan(
        pan, limits: MirrorGeometry.panLimits(pane: pane, fitted: fitted, zoom: clamped))
    // Fill is aspect-fill, but only once the zoom has reached the cover. An
    // animated Fill from Fit, or one a touch stopped, is still on its way: it
    // draws its real rectangle so the touch mapping matches the screen.
    let covering = base == MirrorBaseScale.fill
      && MirrorGeometry.covers(zoom: clamped, pane: pane, fitted: fitted)
    let rect = MirrorGeometry.pictureRect(
      pane: pane, fitted: fitted, zoom: clamped, pan: settledPan, cover: covering)
    return (cover, ceiling, clamped, fitted, settledPan, rect, covering)
  }

  func syncLivePictureGeometry() {
    guard let liveSurface, liveSurface.isIntendedHost(self) else { return }
    // The surface is this view's drawing area: it follows the pane exactly,
    // so a picture rect is never applied to a surface of another size (which
    // would leave the uncovered bands at the right and bottom).
    if liveSurface.frame != bounds { liveSurface.frame = bounds }
    let drawing = picture.flatMap {
      MirrorGeometry.isDrawable(pane: pane, picture: $0) ? pictureDrawing($0) : nil
    }
    let rect = drawing?.rect ?? .zero
    let covering = drawing?.covering ?? false
    let surface = MirrorGeometry.Size(
      width: Double(liveSurface.bounds.width), height: Double(liveSurface.bounds.height))
    // The pinch runs at the touch rate: a repeated placement (a clamped zoom or
    // pan) must not re-enter Core Animation for pixels that are already shown.
    guard placement.take(rect, covering: covering, surface: surface) else { return }
    liveSurface.applyPictureRect(rect, covering: covering)
  }

  /// The native matrix alone: the picture follows the fingers with no JS roundtrip.
  private func applyTransform() {
    syncLivePictureGeometry()
    syncTouchFeedbackGeometry()
  }

  /// The feedback layer is exactly the drawn picture rectangle, and marks are
  /// stored by picture fraction, so zoom, pan, letterboxing and rotation place
  /// them right by construction. A rectangle that moved drops the marks that
  /// belonged to the picture as it was; a zero one has nothing to draw on.
  private func syncTouchFeedbackGeometry() {
    let rect = picture.flatMap {
      MirrorGeometry.isDrawable(pane: pane, picture: $0) ? pictureDrawing($0).rect : nil
    } ?? .zero
    let frame = CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
    if frame != touchFeedbackFrame {
      touchFeedbackFrame = frame
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      touchFeedback.frame = frame
      CATransaction.commit()
      touchFeedback.clear()
      pointerRegionChanged()
    }
    if frame.width <= 0 || frame.height <= 0 { touchFeedback.clear() }
  }

  private func emitViewportChange() {
    onViewportChange(currentViewport())
  }

  private func sendViewportChange() {
    applyTransform()
    emitViewportChange()
  }

  /// Intermediate pinch and pan moves: the native transform applies on every
  /// sample, so the surface shows the newest one on the next frame. Only the
  /// JavaScript viewport event goes out at most 30 times a second (§4.4), with
  /// one trailing delivery of the latest state so the newest move is never
  /// dropped. Classification and settle events stay immediate.
  private var trailingWork: DispatchWorkItem?

  private func sendViewportChangeThrottled() {
    applyTransform()
    switch emitCadence.offer(now: Self.monotonicMillis()) {
    case .emitNow:
      // The pending delivery would only repeat this state: drop it.
      cancelTrailingDelivery()
      emitViewportChange()
    case let .emitLater(delayMs):
      let work = DispatchWorkItem { [weak self] in
        guard let self else { return }
        self.trailingWork = nil
        self.emitCadence.delivered(now: Self.monotonicMillis())
        self.emitViewportChange()
      }
      trailingWork = work
      DispatchQueue.main.asyncAfter(
        deadline: .now() + .milliseconds(Int(delayMs)), execute: work)
    case .keepPending:
      break
    }
  }

  /// Monotonic milliseconds: one clock for the cadence and its deadline.
  private nonisolated static func monotonicMillis() -> Int64 {
    Int64(DispatchTime.now().uptimeNanoseconds / 1_000_000)
  }

  private func cancelTrailingDelivery() {
    trailingWork?.cancel()
    trailingWork = nil
    emitCadence.cancel()
  }

  /// Deliver the newest throttled viewport now. Used when a stroke ends: the
  /// final pan must be the one the layer shows and input maps through.
  private func flushTrailingDelivery() {
    guard trailingWork != nil else { return }
    cancelTrailingDelivery()
    emitCadence.delivered(now: Self.monotonicMillis())
    emitViewportChange()
  }

  // MARK: - Commands

  func fit(animated: Bool) -> [String: Any] {
    guard activeTouches.isEmpty, let picture, MirrorGeometry.isDrawable(pane: pane, picture: picture)
    else { return currentViewport() }
    cancelZoomAnimation()
    let baseChanged = base != MirrorBaseScale.fit
    base = MirrorBaseScale.fit
    gesture = "idle"
    let start = MirrorZoomAnimation.Frame(zoom: zoom, pan: pan)
    let target = MirrorZoomAnimation.Frame(zoom: MirrorGeometry.minZoom, pan: .zero)
    zoom = target.zoom
    pan = target.pan
    // The command answers with the state it resolved, even while the picture
    // is still travelling there.
    let viewport = currentViewport()
    if let animation = MirrorZoomAnimation.plan(
      animated: MirrorZoomAnimation.animates(animated: animated, baseChanged: baseChanged),
      reduceMotion: UIAccessibility.isReduceMotionEnabled,
      start: start, target: target,
      anchor: MirrorGeometry.Point(x: pane.width / 2, y: pane.height / 2),
      pane: pane, fitted: MirrorGeometry.fittedSize(pane: pane, picture: picture),
      ceiling: ceilingZoom)
    {
      zoom = start.zoom
      pan = start.pan
      startZoomAnimation(animation)
    } else {
      sendViewportChange()
    }
    return viewport
  }

  func setZoom(_ zoom: Double, anchor: MirrorGeometry.Point?, animated: Bool) throws -> [String: Any] {
    guard let picture, MirrorGeometry.isDrawable(pane: pane, picture: picture) else {
      throw MirrorModuleError.noPicture
    }
    // The rollback snapshot is live even before classification and during scroll.
    guard activeTouches.isEmpty else { return currentViewport() }
    cancelZoomAnimation()
    let ceiling = MirrorGeometry.maxZoom(coverZoom: coverZoom)
    // The base is the floor: from Fill a command cannot go under the cover.
    let next = max(MirrorGeometry.clampZoom(zoom, maxZoom: ceiling), baseFloor)
    let fitted = MirrorGeometry.fittedSize(pane: pane, picture: picture)
    let at = anchor ?? MirrorGeometry.Point(x: pane.width / 2, y: pane.height / 2)
    let start = MirrorZoomAnimation.Frame(zoom: self.zoom, pan: pan)
    let target: MirrorZoomAnimation.Frame
    if next == MirrorGeometry.minZoom {
      target = MirrorZoomAnimation.Frame(zoom: next, pan: .zero)
    } else {
      // A set about an anchor is a pinch whose midpoint never moved (§5.4).
      let step = MirrorGeometry.pinchStep(
        zoom: self.zoom, pan: pan, pane: pane, fitted: fitted, maxZoom: ceiling,
        from: at, to: at, factor: next / self.zoom)
      target = MirrorZoomAnimation.Frame(zoom: next, pan: step.pan)
    }
    self.zoom = target.zoom
    pan = target.pan
    // The command answers with the state it resolved, even while the picture
    // is still travelling there.
    let viewport = currentViewport()
    if let animation = MirrorZoomAnimation.plan(
      animated: animated, reduceMotion: UIAccessibility.isReduceMotionEnabled,
      start: start, target: target, anchor: at, pane: pane, fitted: fitted, ceiling: ceiling)
    {
      self.zoom = start.zoom
      pan = start.pan
      startZoomAnimation(animation)
    } else {
      sendViewportChange()
    }
    return viewport
  }

  /// Fill resolves its own target: the cover of this view's committed pane and
  /// picture, computed here on the main thread when the command runs. It never
  /// trusts a ratio JavaScript read earlier, so a resize between the last event
  /// and the press cannot apply an obsolete zoom. It refuses a view whose
  /// surface is no longer presenting the picture.
  func fill(animated: Bool) throws -> [String: Any] {
    guard let picture, MirrorGeometry.isDrawable(pane: pane, picture: picture) else {
      throw MirrorModuleError.noPicture
    }
    // The rollback snapshot is live even before classification and during scroll.
    guard activeTouches.isEmpty else { return currentViewport() }
    // A hosted surface must still be presenting: a detached, hidden or
    // windowless surface is a lost picture even while the cached geometry
    // stays ready. Builds with no live surface keep the command usable.
    if let surface = liveSurface {
      guard session.liveViewHost === self, surface.isIntendedHost(self), window != nil,
        surface.window != nil, surface.superview === self, !surface.isHidden, surface.alpha > 0.01
      else { throw MirrorModuleError.noPicture }
    }
    // The base moves to Fill: a base change establishes a new reference, it
    // does not recentre - the pan stays anchored at the pane centre.
    base = MirrorBaseScale.fill
    let cover = MirrorGeometry.coverZoom(pane: pane, picture: picture)
    return try setZoom(cover, anchor: nil, animated: animated)
  }

  func zoomBy(_ factor: Double, anchor: MirrorGeometry.Point?, animated: Bool) throws -> [String: Any] {
    guard picture != nil else { throw MirrorModuleError.noPicture }
    return try setZoom(zoom * factor, anchor: anchor, animated: animated)
  }

  // MARK: - Animated commands

  /// Drives one command animation on display frames. Every frame is a fresh
  /// pinch step from the start, so the anchor holds and the last frame lands
  /// exactly on the target the command resolved.
  private func startZoomAnimation(_ animation: MirrorZoomAnimation) {
    cancelZoomAnimation()
    zoomAnimation = animation
    zoomAnimationStart = CACurrentMediaTime()
    let link = CADisplayLink(target: self, selector: #selector(zoomAnimationFrame(_:)))
    zoomAnimationLink = link
    link.add(to: .main, forMode: .common)
  }

  @objc private func zoomAnimationFrame(_ link: CADisplayLink) {
    guard let animation = zoomAnimation, let started = zoomAnimationStart else {
      cancelZoomAnimation()
      return
    }
    let elapsed = Int64(max(0, link.timestamp - started) * 1000)
    let frame = animation.frame(at: elapsed)
    zoom = frame.zoom
    pan = frame.pan
    if animation.isFinished(at: elapsed) {
      zoom = animation.target.zoom
      pan = animation.target.pan
      cancelZoomAnimation()
      cancelTrailingDelivery()
      sendViewportChange()
      return
    }
    sendViewportChangeThrottled()
  }

  /// A new command or a touch drops the animation. The drawing stays where
  /// the last frame put it: cancelling never jumps to the abandoned target.
  private func cancelZoomAnimation() {
    zoomAnimationLink?.invalidate()
    zoomAnimationLink = nil
    zoomAnimation = nil
    zoomAnimationStart = nil
  }

  /// Fill's base is a floor even when a touch stops its animation: the drawing
  /// lands on the cover instead of resting letterboxed while still reporting
  /// Fill. Fit is not held, so a Fit animation still stops where it is.
  private func holdBaseFloor() {
    guard base == MirrorBaseScale.fill, let picture,
      MirrorGeometry.isDrawable(pane: pane, picture: picture) else { return }
    let floor = base.floor(pane: pane, picture: picture)
    guard zoom < floor else { return }
    zoom = floor
    let fitted = MirrorGeometry.fittedSize(pane: pane, picture: picture)
    pan = MirrorGeometry.clampPan(
      pan, limits: MirrorGeometry.panLimits(pane: pane, fitted: fitted, zoom: floor))
  }

  // MARK: - Layout (§5.5)

  override func layoutSubviews() {
    super.layoutSubviews()
    MainActor.assumeIsolated {
      guard canAttachToSession else { return }
      let previous = pane
      syncPane(publishForHost: false)
      // A layout or keyboard resize invalidates an in-flight stroke: its
      // cached fractions belong to the old drawing.
      if pane != previous, !activeTouches.isEmpty { cancelLiveStroke() }
      liveSurface?.reevaluateReady()
      syncTouchFeedbackGeometry()
    }
  }

  @MainActor
  private func syncPane(publishForHost: Bool) {
    let next = MirrorGeometry.Size(width: Double(bounds.width), height: Double(bounds.height))
    let paneChanged = next != pane
    if next.width <= 0 || next.height <= 0 {
      session.controlViewDetached(callbackRegistration)
    }
    if paneChanged {
      updatePane(next)
    }
    deliverForLayout(paneChanged: paneChanged)
    if paneChanged || publishForHost {
      let displayFPS = MirrorScreenRate.maximum(of: window)
      lastDisplayFPS = displayFPS
      session.paneDidChange(next, displayFPS: displayFPS, localCursor: true)
    }
    if publishForHost, preferencesChanged {
      preferencesChanged = false
      let owner = session.ownerEpoch
      guard rateOwner == owner || edgeOwner == owner else { return }
      // React may send just one changed prop after retry. Its sibling comes
      // from this connection's selection, never from an older view update.
      let current = session.streamPreferences
      let rate = rateOwner == nil || rateOwner == owner ? maxFrameRate : current?.maxFrameRate
      let edge = edgeOwner == nil || edgeOwner == owner ? maxStreamLongEdge : current?.maxStreamLongEdge
      session.streamPreferencesDidChange(
        MirrorStreamPreferences(maxFrameRate: rate, maxStreamLongEdge: edge), owner: owner)
    }
    if publishForHost, matchSizeChanged {
      matchSizeChanged = false
      let owner = session.ownerEpoch
      guard matchSizeOwner == nil || matchSizeOwner == owner else { return }
      session.matchRequestSizeDidChange(matchRequestSize, owner: owner)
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
    updateViewportGeometry(pane: next, picture: picture, oldCover: oldCover, oldPane: scalePane)
  }

  /// One emission per layout pass. A pending current frame is consumed first
  /// (viewport, then the picture event); otherwise a single viewport goes
  /// out when the pane changed or the initial delivery is still due. An
  /// empty mount emits one empty viewport; the first real layout with a
  /// cached frame emits one ready viewport, then picture ready.
  private func deliverForLayout(paneChanged: Bool) {
    MainActor.assumeIsolated {
      if let last = session.lastFrame {
        if last.id != appliedFrameId, window != nil, MirrorGeometry.isDrawable(pane: pane, picture: last.size) {
          didDeliverInitial = true
          applyFirstFrame(id: last.id, size: last.size, target: last.target)
          return
        }
        if last.id == appliedFrameId, let picture, picture != last.size {
          applyPictureSizeChanged(id: last.id, size: last.size)
          return
        }
      } else if picture != nil {
        clearPicture()
        return
      }
      if paneChanged || !didDeliverInitial {
        didDeliverInitial = true
        sendViewportChange()
      }
    }
  }

  private func updateViewportGeometry(
    pane: MirrorGeometry.Size, picture: MirrorGeometry.Size,
    oldCover: Double?, oldPane: MirrorGeometry.Size
  ) {
    // A resize or a new picture supersedes the frames the animation planned,
    // not the command: land on its target so Fit stays at 1 and Fill retargets
    // the new cover. Stopping at the last frame would stick a Fit from Fill at
    // an intermediate zoom such as 1.4x.
    if let animation = zoomAnimation {
      zoom = animation.target.zoom
      pan = animation.target.pan
    }
    cancelZoomAnimation()
    let resolved = resolveGeometry(
      zoom: zoom, pan: pan, pane: pane, picture: picture, oldCover: oldCover, oldPane: oldPane)
    zoom = resolved.zoom
    pan = resolved.pan
    if !activeTouches.isEmpty, strokeMode != .cancelled {
      let rollback = resolveGeometry(
        zoom: strokeStart.zoom, pan: strokeStart.pan, pane: pane, picture: picture,
        oldCover: oldCover, oldPane: oldPane)
      strokeStart = Stroke(zoom: rollback.zoom, pan: rollback.pan)
    }
    lastDrawable = LastDrawable(pane: pane, cover: MirrorGeometry.coverZoom(pane: pane, picture: picture))
  }

  /// §5.5 for a new pane, a new picture, or both. Fit first: a view at zoom
  /// 1 stays fitted, even when the shapes matched and zoom 1 was also the
  /// cover. Cover only from above fit. Anything else keeps its value, held
  /// to the new range. The pan scales with the pane and is held to the new
  /// limits. The base is the floor throughout: a Fill drawing never drops
  /// under the new cover, whatever the resize, so a Fill view cannot come
  /// back reporting fit.
  private func resolveGeometry(
    zoom: Double, pan: MirrorGeometry.Point,
    pane: MirrorGeometry.Size, picture: MirrorGeometry.Size,
    oldCover: Double?, oldPane: MirrorGeometry.Size
  ) -> (zoom: Double, pan: MirrorGeometry.Point) {
    let cover = MirrorGeometry.coverZoom(pane: pane, picture: picture)
    let ceiling = MirrorGeometry.maxZoom(coverZoom: cover)
    let fitted = MirrorGeometry.fittedSize(pane: pane, picture: picture)
    let scaleX = oldPane.width > 0 ? pane.width / oldPane.width : 1
    let scaleY = oldPane.height > 0 ? pane.height / oldPane.height : 1
    let scaled = MirrorGeometry.Point(x: pan.x * scaleX, y: pan.y * scaleY)
    let raw: (zoom: Double, pan: MirrorGeometry.Point)
    if zoom == MirrorGeometry.minZoom {
      raw = (MirrorGeometry.minZoom, .zero)
    } else if let oldCover, zoom == oldCover {
      raw = (cover, MirrorGeometry.clampPan(
        scaled, limits: MirrorGeometry.panLimits(pane: pane, fitted: fitted, zoom: cover)))
    } else {
      let kept = MirrorGeometry.clampZoom(zoom, maxZoom: ceiling)
      raw = kept == MirrorGeometry.minZoom
        ? (kept, .zero)
        : (kept, MirrorGeometry.clampPan(
          scaled, limits: MirrorGeometry.panLimits(pane: pane, fitted: fitted, zoom: kept)))
    }
    // The base is the floor: a Fill base retargets whatever the zoom reads,
    // even a stale fit, up to the new cover.
    if base == MirrorBaseScale.fill, raw.zoom < cover {
      return (cover, MirrorGeometry.clampPan(
        raw.pan, limits: MirrorGeometry.panLimits(pane: pane, fitted: fitted, zoom: cover)))
    }
    return raw
  }

  // MARK: - Mouse and trackpad

  private var hardware = MirrorHardwarePointer<MirrorControlLease>()
  private var hoverLink: CADisplayLink?
  private var wheelLease: MirrorControlLease?
  private weak var secondaryTouch: UITouch?
  private var mousePrimary = false
  private var mouseDragged = false
  private lazy var wheel = UIPanGestureRecognizer(target: self, action: #selector(wheelChanged))
  /// The Mac's pointer shape (kind 14), drawn under the hover location while
  /// an indirect pointer is over the picture. iPadOS has no public API for a
  /// custom pointer image, so the system pointer is hidden and this layer is
  /// shown instead.
  private var macCursor: MirrorCursorSprite?
  /// The last indirect-pointer location, in this view's coordinates.
  private var hoverAt: CGPoint?
  /// The one pointer region over the picture; style is hidden only for it.
  private static let picturePointerRegion = "mirror.picture"
  private lazy var macCursorLayer: CALayer = {
    let cursor = CALayer()
    cursor.opacity = 0
    cursor.zPosition = 2
    cursor.contentsGravity = .resize
    layer.addSublayer(cursor)
    return cursor
  }()
  private lazy var pointerInteraction = UIPointerInteraction(delegate: self)

  private func installHardwareInput() {
    guard wheel.view == nil else { return }
    wheel.allowedScrollTypesMask = .all
    wheel.allowedTouchTypes = []
    wheel.cancelsTouchesInView = false
    addGestureRecognizer(wheel)
    let hover = UIHoverGestureRecognizer(target: self, action: #selector(hoverChanged))
    hover.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
    hover.cancelsTouchesInView = false
    addGestureRecognizer(hover)
    addInteraction(pointerInteraction)
  }

  private func cancelHardwareInput() {
    wheelLease = nil
    hardware.cancel()
    hoverLink?.invalidate()
    hoverLink = nil
  }

  // MARK: - Dropping files

  private var dropInteraction: UIDropInteraction?
  /// The drop being copied right now: one at a time, so two drags never share
  /// one owner or one store.
  private var dropReceiver: MirrorDropReceiver?

  /// Installed once per view lifetime. Kept through a detach: the interaction
  /// is inert while the view has no window (the proposal is forbidden).
  private func installDropInteraction() {
    guard dropInteraction == nil else { return }
    let interaction = UIDropInteraction(delegate: self)
    addInteraction(interaction)
    dropInteraction = interaction
  }

  /// The drawn picture's rectangle in this view, or nil when nothing is drawn.
  private var pictureFrame: CGRect? {
    guard let picture, MirrorGeometry.isDrawable(pane: pane, picture: picture) else { return nil }
    let rect = pictureDrawing(picture).rect
    return CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
  }

  /// The session's Mac pointer shape changed: keep the last usable image when
  /// the new one does not decode, and let the pointer region re-read it.
  @MainActor
  private func cursorShapeChanged() {
    macCursor = session.cursorSprite
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if let cursor = macCursor, cursor.size.width > 0, cursor.size.height > 0 {
      macCursorLayer.contents = cursor.image
      macCursorLayer.bounds = CGRect(origin: .zero, size: cursor.size)
      macCursorLayer.anchorPoint = CGPoint(
        x: cursor.hotspot.x / cursor.size.width,
        y: cursor.hotspot.y / cursor.size.height)
      let scale = window?.screen.scale ?? traitCollection.displayScale
      macCursorLayer.contentsScale = scale > 0 ? scale : 2
    } else {
      macCursorLayer.contents = nil
    }
    CATransaction.commit()
    pointerRegionChanged()
  }

  /// Draws the Mac's pointer under the hover location, tip on the point, when
  /// that location is over the picture. Touch and Pencil never come here: the
  /// hover recognizer takes only indirect pointers.
  private func placeMacCursor() {
    guard let at = hoverAt, macCursor != nil, let frame = pictureFrame,
      frame.contains(at), liveSurface?.isSelectingText != true
    else {
      hideMacCursor()
      return
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    macCursorLayer.position = at
    macCursorLayer.opacity = 1
    CATransaction.commit()
  }

  private func hideMacCursor() {
    guard macCursorLayer.opacity != 0 else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    macCursorLayer.opacity = 0
    CATransaction.commit()
  }

  /// The picture moved or the shape changed: the pointer region follows it.
  private func pointerRegionChanged() {
    pointerInteraction.invalidate()
    placeMacCursor()
  }

  private var pointerLease: MirrorControlLease? {
    session.currentPointerLease(from: self, registration: callbackRegistration)
  }

  @objc private func wheelChanged(_ recognizer: UIPanGestureRecognizer) {
    guard liveSurface?.isSelectingText != true else { return }
    cancelZoomAnimation()
    hardware.cancel()
    let delta = recognizer.translation(in: self)
    recognizer.setTranslation(.zero, in: self)
    if recognizer.state == .began { wheelLease = pointerLease }
    defer {
      if recognizer.state != .began && recognizer.state != .changed { wheelLease = nil }
    }
    guard recognizer.state == .began || recognizer.state == .changed || recognizer.state == .ended,
          let wheelLease, wheelLease == pointerLease else { return }
    hardwareSample(recognizer.location(in: self), delta: delta)
  }

  @objc private func hoverChanged(_ recognizer: UIHoverGestureRecognizer) {
    let at = recognizer.location(in: self)
    switch recognizer.state {
    case .began, .changed:
      hoverAt = at
      placeMacCursor()
    default:
      hoverAt = nil
      hideMacCursor()
    }
    guard liveSurface?.isSelectingText != true else { return }
    hardware.cancel()
    guard recognizer.state == .began || recognizer.state == .changed,
          wheelLease == nil, secondaryTouch == nil else { return }
    hardwareSample(at)
    if hardware.hasHover && hoverLink == nil {
      let link = CADisplayLink(target: self, selector: #selector(flushHover))
      hoverLink = link
      link.add(to: .main, forMode: .common)
    }
  }

  @objc private func flushHover() {
    hoverLink?.invalidate()
    hoverLink = nil
    guard let at = hardware.take(lease: pointerLease),
          let stroke = session.beginControlStroke(from: self, registration: callbackRegistration, hover: true)
    else { return }
    stroke.send(.pointer(action: "move", x: at.x, y: at.y))
    stroke.end()
  }

  private func hardwareSample(_ at: CGPoint, secondary: Bool = false, delta: CGPoint? = nil) {
    guard activeTouches.isEmpty, let picture, let lease = pointerLease else { return }
    let point = MirrorGeometry.Point(x: at.x, y: at.y)
    var end: MirrorGeometry.Point?
    if let delta {
      end = frameFraction(at: .init(x: at.x + delta.x, y: at.y + delta.y), picture: picture)
      guard end != nil else { return }
    }
    let events = hardware.sample(
      lease: lease,
      direct: session.inputMode == .directTouch && !lease.singleWindow,
      raw: frameFraction(at: point, picture: picture), picture: picture, secondary: secondary, wheelEnd: end)
    guard !events.isEmpty,
          let stroke = session.beginControlStroke(from: self, registration: callbackRegistration) else { return }
    for event in events {
      switch event {
      case let .pointer(action, fraction):
        notePointerPress(action)
        stroke.send(.pointer(action: action, x: fraction.x, y: fraction.y))
        if action == "rightUp" {
          if session.inputMode == .touchpad { trackpad.mouseReleased(at: fraction) }
          touchFeedback.secondaryTap(at: fraction)
        }
      case let .scroll(x, y, dx, dy):
        stroke.send(.scroll(x: x, y: y, dx: dx, dy: dy))
      }
    }
    stroke.end()
  }

  // MARK: - Touches

  private func point(_ touch: UITouch) -> MirrorGeometry.Point {
    let at = touch.location(in: self)
    return MirrorGeometry.Point(x: Double(at.x), y: Double(at.y))
  }

  /// Spacing and midpoint of the two active touches in one pass. This runs on
  /// every move sample, so it builds no array; the formulas are the symmetric
  /// ones the old `[Point]` helpers used.
  private func twoFingerGeometry() -> (spacing: Double, mid: MirrorGeometry.Point) {
    var first: CGPoint?
    for at in activeTouches.values {
      guard let a = first else {
        first = at
        continue
      }
      let ax = Double(a.x), ay = Double(a.y)
      let bx = Double(at.x), by = Double(at.y)
      return (hypot(bx - ax, by - ay), MirrorGeometry.Point(x: (ax + bx) / 2, y: (ay + by) / 2))
    }
    return (0, .zero)
  }

  /// UIKit's counterpart of Android's requestDisallowInterceptTouchEvent:
  /// when an ancestor's gesture recognizer (a parent scroll view's pan, say)
  /// is about to begin and would cancel the touches hit-tested to this view,
  /// UIKit asks this view first. A two-finger stream is the mirror's, so the
  /// ancestor fails instead of sending touchesCancelled mid-pinch; a
  /// one-finger stream keeps the system's edge gestures alive.
  ///
  /// A UIScrollView ancestor also has its own documented switches
  /// (`canCancelContentTouches`, `delaysContentTouches`) that its owner can
  /// set. UIKit has no per-child request like Android's, so this hook is the
  /// supported per-view part.
  override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
    guard activeTouches.count >= 2 else { return true }
    guard let owner = gestureRecognizer.view, owner !== self, !owner.isDescendant(of: self)
    else { return true }
    return false
  }

  /// Reports that the person used this device while another one has control.
  /// The input itself goes nowhere: a stroke keeps the lease it landed with.
  private func takeControlIfHeld() {
    guard session.controlHold == .taken, picture != nil, session.liveViewHost === self else { return }
    onTakeControl([:])
  }

  /// While another device has control this view holds the hardware keyboard the
  /// Mac's field just gave up, so a key can take control back. No software
  /// keyboard follows: this view is not a text input.
  override var canBecomeFirstResponder: Bool { session.controlHold == .taken }

  override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    // The still owns the keys while it is up: Escape only ends it, nothing
    // reaches the Mac.
    if liveSurface?.isSelectingText == true {
      if presses.contains(where: { $0.key?.keyCode == .keyboardEscape }) {
        endTextSelection(.left)
      }
      return
    }
    // While the keyboard field owns the keys it has already noted these.
    let typed = keyboardBridge == nil && notePresses(presses, phase: .began)
    guard session.controlHold == .taken, typed else {
      super.pressesBegan(presses, with: event)
      return
    }
    takeControlIfHeld()
  }

  override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    if liveSurface?.isSelectingText == true { return }
    notePresses(presses, phase: .ended)
    super.pressesEnded(presses, with: event)
  }

  override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    if liveSurface?.isSelectingText == true { return }
    // A cancel is not a lift: the key may still be held and repeat.
    notePresses(presses, phase: .cancelled)
    super.pressesCancelled(presses, with: event)
  }

  /// Whether a key was newly pressed. A lone modifier never counts: it may be
  /// the start of a system shortcut such as Cmd-Tab.
  @discardableResult
  private func notePresses(_ presses: Set<UIPress>, phase: MirrorPressPhase) -> Bool {
    var typed = false
    for press in presses {
      guard let key = press.key else { continue }
      let usage = UInt16(truncatingIfNeeded: key.keyCode.rawValue)
      if keyEdges.press(usage, phase: phase, at: press.timestamp) { typed = true }
    }
    return typed
  }

  /// Takes the hardware keys while another device has control, unless the
  /// person is typing somewhere else in the app, and gives them back after.
  private func listenForKeys() {
    guard canBecomeFirstResponder else {
      if isFirstResponder { resignFirstResponder() }
      return
    }
    guard let window, session.liveViewHost === self, !isFirstResponder,
      !Self.hasFirstResponder(in: window) else { return }
    becomeFirstResponder()
  }

  private static func hasFirstResponder(in view: UIView) -> Bool {
    view.isFirstResponder || view.subviews.contains { hasFirstResponder(in: $0) }
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
    // A touch owns the picture: an animated command stops where it is, and a
    // stopped Fill lands on its cover rather than a letterboxed frame.
    cancelZoomAnimation()
    holdBaseFloor()
    if activeTouches.isEmpty { takeControlIfHeld() }
    hardware.cancel()
    var touches = touches
    if event?.buttonMask.contains(.secondary) == true,
       let mouse = touches.first(where: { $0.type == .indirectPointer }) {
      secondaryTouch = mouse
      hardwareSample(mouse.location(in: self), secondary: true)
      touches.remove(mouse)
      if touches.isEmpty { return }
    }
    // Never interpret a mouse button as a second finger (or vice versa).
    let mouse = (activeTouches.keys.first ?? touches.first)?.type == .indirectPointer
    touches = touches.filter { ($0.type == .indirectPointer) == mouse }
    guard !touches.isEmpty else { return }
    // The first contact owns the gesture. A later grant or a replacement
    // finger cannot convert an ongoing local stroke into remote input.
    if activeTouches.isEmpty {
      mayControlStroke = session.controlInputArmed && callbackRegistration != nil
        && session.liveViewHost === self && callbackRegistration == session.viewCallbackOwner
    } else if activeTouches.count == 1 && strokeMode == .none && !trackpadActive {
      mayControlStroke = false
    }
    if strokeMode == .cancelled {
      // Latched: new fingers are tracked but ignored until every finger lifts.
      for touch in touches { activeTouches[touch] = touch.location(in: self) }
      return
    }
    // A new contact owns the view: the last pinch's pending ask is stale.
    cancelLiftAsk()
    for touch in touches { activeTouches[touch] = touch.location(in: self) }
    if !mouse && (trackpadActive || canStartTrackpad) {
      if trackpadBegan(time: touches.first?.timestamp ?? 0) { return }
    }
    switch activeTouches.count {
    case 1:
      strokeMode = .pointer
      pinch = nil
      twoFinger = nil
      strokeStart = Stroke(zoom: zoom, pan: pan)
      if let touch = touches.first {
        beginPointer(at: point(touch), mouse: mouse)
      }
    case 2 where strokeMode == .pinch || strokeMode == .scroll:
      // A finger came back down mid-stroke: re-baseline the spacing and
      // midpoint. The stroke stays classified; no new began event.
      rebaselineTwoFinger()
    case 2:
      // A second finger before the tap committed cancels it with zero
      // packets, then balances any press that was already sent. Eligibility
      // is captured here, at landing: a grant that arrives mid-gesture can
      // never turn this pan into Mac scroll, and a committed drag can never
      // end as a secondary click. A first finger that landed local stays
      // local until every finger lifts, even across a grant or revocation.
      // A second finger is never a tap: forget a pending first tap.
      doubleTap.cancel()
      let firstFingerLocal = !mayControlStroke || panAnchor != nil
      let wasCommitted = press.isDown || strokeLease != nil
      cancelPendingTap()
      pendingStroke?.end()
      pendingStroke = nil
      releasePointer(at: nil)
      twoFingerLease?.end()
      twoFingerLease = firstFingerLocal ? nil : session.beginControlStroke(from: self, registration: callbackRegistration)
      scrollRemote = false
      panCandidate = nil
      strokeMode = .none // decided on the first decisive move
      strokeStart = Stroke(zoom: zoom, pan: pan)
      twoFinger = MirrorTwoFingerGesture(slop: Self.touchSlop, pinchEnabled: pinchEnabled)
      rebaselineTwoFinger()
      twoFingerTap = (wasCommitted || twoFingerLease == nil) ? nil : strokeMidpoint
    default:
      cancelStroke()
    }
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
    let touches = touches.filter { activeTouches[$0] != nil }
    guard !touches.isEmpty else { return }
    for touch in touches { activeTouches[touch] = touch.location(in: self) }
    if trackpadActive {
      trackpadMoved(touches)
      return
    }
    // Any move after a two-finger landing makes the secondary-click
    // candidate no longer a stationary tap.
    if activeTouches.count == 1 { twoFingerTap = nil }
    switch (activeTouches.count, strokeMode) {
    case (2, .none):
      // Classify, then apply the first step from the landing baseline so the
      // classifying move already zooms or scrolls. An ambiguous sample
      // changes nothing and waits for a decisive one.
      let (spacingNow, midNow) = twoFingerGeometry()
      switch classifyTwoFinger() {
      case .pinch:
        if strokeSpacing > 0 {
          startPinch()
          applyPinchSample(spacing: spacingNow, mid: midNow)
        }
      case .scroll:
        // The first scroll displacement is measured from the landing
        // midpoint, never lost when classification resets the baseline.
        sendTwoFingerScroll(from: strokeMidpoint, to: midNow)
      default:
        break
      }
      lastSpacing = spacingNow
      lastMidpoint = midNow
    case (2, .pinch):
      applyTwoFingerMove()
    case (2, .scroll):
      let (spacingNow, midNow) = twoFingerGeometry()
      sendTwoFingerScroll(from: lastMidpoint, to: midNow)
      lastSpacing = spacingNow
      lastMidpoint = midNow
    case (1, .pointer):
      if let touch = activeTouches.keys.first {
        let at = point(touch)
        if press.isDown || pendingFraction != nil {
          movePointer(at: at)
        } else if let anchor = panAnchor {
          // View-only (or a press that started on the letterbox): local pan.
          panBy(MirrorGeometry.Point(x: at.x - anchor.x, y: at.y - anchor.y))
          panAnchor = at
        }
      }
    default:
      // .cancelled, or the single finger of a stroke that stays classified
      // as a pinch: ignored until the second finger returns or lifts.
      break
    }
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
    var touches = touches
    if let mouse = secondaryTouch, touches.remove(mouse) != nil { secondaryTouch = nil }
    touches = touches.filter { activeTouches[$0] != nil }
    guard !touches.isEmpty else { return }
    let lifted = touches.first.map { point($0) }
    for touch in touches { activeTouches.removeValue(forKey: touch) }
    if trackpadActive {
      trackpadEnded(lifted: lifted, time: touches.first?.timestamp ?? 0)
      return
    }
    liftTransition(lifted: lifted)
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
    var touches = touches
    if let mouse = secondaryTouch, touches.remove(mouse) != nil { secondaryTouch = nil }
    touches = touches.filter { activeTouches[$0] != nil }
    guard !touches.isEmpty else { return }
    if trackpadActive {
      for touch in touches { activeTouches.removeValue(forKey: touch) }
      discardTrackpad()
      if activeTouches.isEmpty { endStroke() }
      return
    }
    // System cancellation takes over: balance what the press still holds,
    // send no click, and latch out whatever fingers remain.
    cancelHoldTimer()
    pendingFraction = nil
    twoFingerTap = nil
    doubleTap.cancel()
    pendingStroke?.end()
    pendingStroke = nil
    twoFingerLease?.end()
    twoFingerLease = nil
    scrollRemote = false
    releasePointer(at: nil)
    touchFeedback.clear()
    for touch in touches { activeTouches.removeValue(forKey: touch) }
    if activeTouches.isEmpty {
      endStroke()
    } else {
      strokeMode = .cancelled
    }
    // An interrupted stroke is not a settle: no keyframe ask.
    cancelLiftAsk()
  }

  private func rebaselineTwoFinger() {
    let (spacing, mid) = twoFingerGeometry()
    strokeSpacing = spacing
    strokeMidpoint = mid
    lastSpacing = strokeSpacing
    lastMidpoint = strokeMidpoint
    pinch?.rebaseline(spacing: strokeSpacing, mid: strokeMidpoint)
    twoFinger?.rebaseline(spacing: strokeSpacing, mid: strokeMidpoint)
  }

  private func classifyTwoFinger() -> StrokeMode {
    let (spacingNow, midNow) = twoFingerGeometry()
    // Two fingers are a pinch when their spacing changes and the Mac's scroll
    // when their midpoint moves. One stroke is classified once: an ambiguous
    // sample leaves it undecided, and a decided one never changes (§4.4). A
    // pinch stays local and gives its captured lease back.
    twoFingerTap = nil
    let decision = twoFinger?.sample(spacing: spacingNow, mid: midNow) ?? .undecided
    if decision == .undecided { return .none }
    if decision == .pinch {
      strokeMode = .pinch
      twoFingerLease?.end()
      twoFingerLease = nil
    } else {
      strokeMode = .scroll
      scrollRemote = twoFingerLease != nil
    }
    lastSpacing = spacingNow
    lastMidpoint = midNow
    if strokeMode == .pinch {
      gesture = "pinching"
      sendViewportChange()
    } else if let picture {
      // A scroll sends only when its landing midpoint started on the
      // frame. A later re-baseline does not change this.
      let fraction = frameFraction(at: strokeMidpoint, picture: picture)
      scrollInFrame = fraction.map(MirrorGeometry.isInsideFrame) ?? false
    } else {
      scrollInFrame = false
    }
    return strokeMode
  }

  /// Opens the classified pinch at the landing baseline the first step zooms from.
  private func startPinch() {
    guard let picture, MirrorGeometry.isDrawable(pane: pane, picture: picture), strokeSpacing > 0
    else { return }
    // The base freezes for the stroke: the gesture magnifies on top of it and
    // never toggles it, and a Fill stroke floors at the cover from the first
    // sample. A mid-stroke base change cannot happen: every command and
    // resize cancels the stroke first.
    pinch = MirrorPinchStroke(
      pane: pane, picture: picture, ceiling: ceilingZoom,
      startZoom: zoom, startPan: pan, spacing: strokeSpacing, mid: strokeMidpoint,
      base: base)
  }

  private func applyPinchSample(spacing: Double, mid: MirrorGeometry.Point) {
    guard let pinch, pinch.sample(spacing: spacing, mid: mid) else { return }
    zoom = pinch.zoom
    pan = pinch.pan
    sendViewportChangeThrottled()
  }

  private func applyTwoFingerMove() {
    guard strokeMode == .pinch else { return }
    let (spacingNow, midNow) = twoFingerGeometry()
    applyPinchSample(spacing: spacingNow, mid: midNow)
  }

  private func sendTwoFingerScroll(from: MirrorGeometry.Point, to: MirrorGeometry.Point) {
    guard let picture else { return }
    if scrollRemote, let stroke = twoFingerLease {
      guard scrollInFrame,
        let fromFrac = frameFraction(at: from, picture: picture),
        let toFrac = frameFraction(at: to, picture: picture)
      else { return }
      let scroll = MirrorGeometry.frameScroll(from: fromFrac, to: toFrac, picture: picture)
      stroke.send(MirrorInput.scroll(x: scroll.x, y: scroll.y, dx: scroll.dx, dy: scroll.dy))
    } else {
      // View-only, or a gesture that landed without a grant: two fingers pan
      // the zoomed picture locally for the whole stroke.
      panBy(MirrorGeometry.Point(x: to.x - from.x, y: to.y - from.y))
    }
  }

  private func liftTransition(lifted: MirrorGeometry.Point?) {
    if activeTouches.isEmpty {
      if strokeMode == .pointer, let at = lifted {
        if press.isDown {
          // A committed press ends with its one up.
          releasePointer(at: at)
          doubleTap.cancel()
        } else {
          // A tap is down + up after lift, sent together or not at all.
          if sendTap() {
            // The taps went to the Mac as clicks: a double-tap there is a
            // double-click, never a local zoom reset.
            doubleTap.cancel()
          } else if let picture,
            hypot(at.x - downPoint.x, at.y - downPoint.y) <= Self.touchSlop,
            let frac = frameFraction(at: at, picture: picture),
            MirrorGeometry.isInsideFrame(frac)
          {
            // No lease, so no wire — but a stationary in-frame lift still
            // completes a double-tap, the way the view-only tap does.
            noteDoubleTap(at: at)
          } else {
            doubleTap.cancel()
          }
        }
      } else if strokeMode == .none, let tap = twoFingerTap {
        // A two-finger tap that neither pinched nor scrolled is the explicit
        // secondary click.
        doubleTap.cancel()
        sendSecondaryClick(at: tap)
      }
      twoFingerTap = nil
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
  /// never ends a stroke that is not over. The restored values are held to
  /// the current drawing, so what is sent always matches what is shown.
  private func cancelStroke() {
    releasePointer(at: nil)
    pendingFraction = nil
    panCandidate = nil
    twoFingerTap = nil
    doubleTap.cancel()
    pendingStroke?.end()
    pendingStroke = nil
    twoFingerLease?.end()
    twoFingerLease = nil
    scrollRemote = false
    if let picture, MirrorGeometry.isDrawable(pane: pane, picture: picture) {
      let resolved = resolveGeometry(
        zoom: strokeStart.zoom, pan: strokeStart.pan, pane: pane, picture: picture,
        oldCover: nil, oldPane: pane)
      zoom = resolved.zoom
      pan = resolved.pan
    }
    gesture = "idle"
    strokeMode = .cancelled
    pinch = nil
    twoFinger = nil
    scrollInFrame = false
    cancelHoldTimer()
    cancelTrailingDelivery()
    touchFeedback.clear()
    cancelLiftAsk()
    sendViewportChange()
  }

  /// Drop everything that belonged to a drawing or lease that is gone. Never
  /// sends a click: a committed press is balanced once, and fingers still
  /// down stay latched out until they lift.
  private func discardGesture(balancePress: Bool) {
    cancelHardwareInput()
    cancelHoldTimer()
    cancelTrailingDelivery()
    cancelZoomAnimation()
    doubleTap.cancel()
    pinch = nil
    twoFinger = nil
    discardTrackpad()
    pendingFraction = nil
    twoFingerTap = nil
    pendingStroke?.end()
    pendingStroke = nil
    twoFingerLease?.end()
    twoFingerLease = nil
    scrollRemote = false
    scrollInFrame = false
    if balancePress {
      releasePointer(at: nil)
    } else {
      _ = press.release(nil)
      strokeLease = nil
    }
    panAnchor = nil
    panCandidate = nil
    touchFeedback.clear()
    if !activeTouches.isEmpty { strokeMode = .cancelled }
  }

  private func endStroke() {
    let mode = strokeMode
    strokeMode = .none
    panCandidate = nil
    pinch = nil
    twoFinger = nil
    scrollInFrame = false
    twoFingerLease?.end()
    twoFingerLease = nil
    scrollRemote = false
    if mode == .pinch {
      cancelTrailingDelivery()
    } else {
      // A throttled local pan must reach the layer before the stroke ends:
      // input maps through `pan`, and the next tap would otherwise compute a
      // rectangle the layer never received.
      flushTrailingDelivery()
    }
    guard mode == .pinch else {
      if gesture != "idle" {
        gesture = "idle"
        sendViewportChange()
      }
      return
    }
    // Settle the gesture factor against the frozen base (§5.4): within 2% of
    // the base it rests at the base, otherwise it stays. The absolute cover
    // snap is retired from the gesture path - passing through or ending on
    // the cover changes no mode - only the low band is kept.
    let settled = MirrorGeometry.settleStroke(zoom, base: baseFloor)
    zoom = settled
    if settled == MirrorGeometry.minZoom {
      pan = .zero
    } else if let picture {
      let fitted = MirrorGeometry.fittedSize(pane: pane, picture: picture)
      pan = MirrorGeometry.clampPan(
        pan, limits: MirrorGeometry.panLimits(pane: pane, fitted: fitted, zoom: settled))
    }
    // A settled pinch sharper than fit asks for one keyframe after the lift:
    // the decoder redraws the current encode at full detail.
    scheduleLiftAsk(settled)
    gesture = "idle"
    sendViewportChange()
  }

  // MARK: - Sharpness after lift

  /// One keyframe ask after a pinch settled sharper than fit. The delay lets
  /// a continuing pinch-lift-pinch finish; a new stroke, a cancel, a hidden
  /// picture or a teardown drops it through `cancelLiftAsk` before it runs.
  private func scheduleLiftAsk(_ settledZoom: Double) {
    cancelLiftAsk()
    guard let delay = liftAsk.settled(settledZoom, now: Self.monotonicMillis()) else { return }
    let work = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.liftAskWork = nil
      self.runLiftAsk()
    }
    liftAskWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(delay)), execute: work)
  }

  /// The settle's ask is due: send it only while no stroke is active and this
  /// view still shows the picture. The write is the existing kind-44 request;
  /// the grant check there retires it if the picture moved meanwhile.
  private func runLiftAsk() {
    guard strokeMode == .none, activeTouches.isEmpty, zoom > MirrorGeometry.minZoom,
      picture != nil, window != nil, !isHidden, alpha > 0.01,
      appliedFrameId == session.lastFrame?.id,
      UIApplication.shared.applicationState == .active
    else {
      // A new stroke, a Fit or a hidden picture made the settle's ask stale.
      liftAsk.cancel()
      return
    }
    guard liftAsk.take(now: Self.monotonicMillis()) else { return }
    session.requestPictureKeyframe { [weak self] in
      guard let self else { return false }
      return self.window != nil && self.picture != nil
        && self.appliedFrameId == self.session.lastFrame?.id
    }
  }

  private func cancelLiftAsk() {
    liftAsk.cancel()
    liftAskWork?.cancel()
    liftAskWork = nil
  }

  /// The drawing exactly as it is shown: zoom and pan held to the current
  /// pane and picture. Input maps through these values, never the raw ones.
  private func appliedDrawing(
    _ picture: MirrorGeometry.Size
  ) -> (zoom: Double, pan: MirrorGeometry.Point) {
    let drawing = pictureDrawing(picture)
    return (drawing.zoom, drawing.pan)
  }

  /// A touch in the pane as a frame fraction of the applied drawing.
  private func frameFraction(
    at point: MirrorGeometry.Point, picture: MirrorGeometry.Size
  ) -> MirrorGeometry.Point? {
    let drawing = appliedDrawing(picture)
    return MirrorGeometry.frameFraction(
      point: point, pane: pane, picture: picture, zoom: drawing.zoom, pan: drawing.pan)
  }

  // MARK: - Input (mapped back through zoom and pan, then normalized to
  // frame fractions; the caller converts nothing)

  private func beginPointer(at point: MirrorGeometry.Point, mouse: Bool) {
    releasePointer(at: nil)
    mousePrimary = mouse
    mouseDragged = false
    pendingStroke?.end()
    pendingStroke = nil
    downPoint = point
    holdFired = false
    pendingFraction = nil
    panAnchor = nil
    panCandidate = nil
    cancelHoldTimer()
    guard let picture else { return }
    let raw = frameFraction(at: point, picture: picture)
    guard mayControlStroke, session.controlInputArmed, let stroke = session.beginControlStroke(from: self, registration: callbackRegistration) else {
      // No approved grant: one finger pans the zoomed picture locally.
      panAnchor = point
      return
    }
    guard let frac = raw, MirrorGeometry.isInsideFrame(frac) else {
      // A press on the letterbox is still a local pan, never Mac input.
      stroke.end()
      panAnchor = point
      return
    }
    // Capture the lease now. Only fingers wait for gesture classification.
    pendingStroke = stroke
    pendingFraction = MirrorGeometry.clampToFrame(frac, picture: picture)
    // While the picture is cropped a drag is a pan. Keep the click pending
    // until the slop decides: a hold commits it, a drag pans instead.
    if hasRoomToPan(picture) { panCandidate = point }
    if mouse {
      commitPointer()
      return
    }
    holdTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
      guard let self, self.strokeMode == .pointer, !self.press.isDown else { return }
      self.holdFired = true
      self.commitPointer()
    }
  }

  /// Whether this drawing is larger than the pane on either axis, so a pan
  /// would reveal something. Fill without a crop has nothing to pan to.
  private func hasRoomToPan(_ picture: MirrorGeometry.Size) -> Bool {
    let fitted = MirrorGeometry.fittedSize(pane: pane, picture: picture)
    let limits = MirrorGeometry.panLimits(pane: pane, fitted: fitted, zoom: zoom)
    return limits.x > 0 || limits.y > 0
  }

  /// The delayed press becomes real only here: a committed hold or a drag
  /// past the slop. The down carries the buffered start and the lease that
  /// was captured when the finger landed.
  private func commitPointer() {
    guard !press.isDown, let frac = pendingFraction, let stroke = pendingStroke,
      let started = press.begin(frac, picture: picture)
    else {
      pendingFraction = nil
      pendingStroke?.end()
      pendingStroke = nil
      return
    }
    // The hold chose the Mac's press: the drag belongs to it now, not a pan.
    panCandidate = nil
    pendingFraction = nil
    pendingStroke = nil
    strokeLease = stroke
    notePointerPress("leftDown")
    stroke.send(MirrorInput.pointer(action: "leftDown", x: started.x, y: started.y))
    touchFeedback.beginHold(at: started)
  }

  private func movePointer(at point: MirrorGeometry.Point) {
    guard let picture else { return }
    if press.isDown {
      let raw = frameFraction(at: point, picture: picture)
      // Every move updates the cache, before the slop test: a nil conversion
      // sends nothing and keeps the cache.
      guard let frac = press.move(raw, picture: picture) else { return }
      if mousePrimary && hypot(point.x - downPoint.x, point.y - downPoint.y) > Self.touchSlop {
        mouseDragged = true
      }
      showAim(frac)
      cancelHoldTimer()
      strokeLease?.send(MirrorInput.pointer(action: "move", x: frac.x, y: frac.y))
      touchFeedback.beginDrag()
      touchFeedback.moveHold(at: frac)
      return
    }
    if let anchor = panCandidate {
      guard hypot(point.x - downPoint.x, point.y - downPoint.y) > Self.touchSlop else { return }
      // The drag is a pan: drop the pending click, send nothing, and let the
      // rest of the stroke ride the ordinary local pan anchor.
      cancelHoldTimer()
      panCandidate = nil
      pendingFraction = nil
      pendingStroke?.end()
      pendingStroke = nil
      panBy(MirrorGeometry.Point(x: point.x - anchor.x, y: point.y - anchor.y))
      panAnchor = point
      return
    }
    guard pendingFraction != nil else { return }
    let raw = frameFraction(at: point, picture: picture)
    guard let frac = raw else { return }
    guard hypot(point.x - downPoint.x, point.y - downPoint.y) > Self.touchSlop else { return }
    // Commit the delayed press at its buffered start, then move here once.
    commitPointer()
    guard press.isDown, let moved = press.move(frac, picture: picture) else { return }
    cancelHoldTimer()
    showAim(moved)
    strokeLease?.send(MirrorInput.pointer(action: "move", x: moved.x, y: moved.y))
  }

  /// The release: cancel the hold, then send `leftUp` with what the press
  /// returns — the clamped point, or the cached fraction when the point is
  /// nil. The only place the press is cleared, besides the connect flush
  /// below (which uses the same cached fraction and also clears).
  private func releasePointer(at point: MirrorGeometry.Point?) {
    hideAim()
    cancelHoldTimer()
    guard press.isDown else {
      pendingFraction = nil
      return
    }
    let raw: MirrorGeometry.Point?
    if let point, let picture {
      raw = frameFraction(at: point, picture: picture)
    } else {
      raw = nil
    }
    guard let frac = press.release(raw, picture: picture) else { return }
    let mouseUp = mousePrimary && raw != nil
    if mouseUp, session.inputMode == .touchpad, let strokeLease, strokeLease.lease == pointerLease {
      trackpad.mouseReleased(at: frac)
    }
    strokeLease?.send(MirrorInput.pointer(action: "leftUp", x: frac.x, y: frac.y),
      tapRelease: mouseUp && !mouseDragged)
    strokeLease?.end()
    strokeLease = nil
    touchFeedback.endHold()
  }

  private func cancelPendingTap() {
    pendingFraction = nil
    cancelHoldTimer()
  }

  /// A stationary tap: down and up leave together at the buffered in-frame
  /// start, under the lease captured when the finger landed. True when a tap
  /// was actually sent; the double-tap detector only ever sees those.
  @discardableResult
  private func sendTap() -> Bool {
    cancelHoldTimer()
    guard let frac = pendingFraction, let stroke = pendingStroke else {
      pendingFraction = nil
      pendingStroke?.end()
      pendingStroke = nil
      return false
    }
    pendingFraction = nil
    pendingStroke = nil
    showAim(frac)
    hideAim()
    notePointerPress("leftDown")
    stroke.send(MirrorInput.pointer(action: "leftDown", x: frac.x, y: frac.y))
    stroke.send(MirrorInput.pointer(action: "leftUp", x: frac.x, y: frac.y), tapRelease: true)
    touchFeedback.tap(at: frac)
    stroke.end()
    return true
  }

  /// A completed single-finger tap's lift in view-only mode: the second of
  /// two quick, close taps returns the drawing to its own base through the
  /// existing Fit/Fill path — local only, no new wire. A controlling tap
  /// never reaches here: the Mac got its clicks. At the base there is
  /// nothing to reset.
  private func noteDoubleTap(at point: MirrorGeometry.Point) {
    guard picture != nil else { doubleTap.cancel(); return }
    guard doubleTap.tap(x: point.x, y: point.y, nowMs: Self.monotonicMillis()) else { return }
    if base == MirrorBaseScale.fill {
      _ = try? fill(animated: false)
    } else if zoom > MirrorGeometry.minZoom {
      _ = fit(animated: false)
    }
  }

  /// The explicit two-finger tap, sent as rightDown + rightUp at the
  /// midpoint under the lease captured when the second finger landed.
  /// Never classified as a pinch or scroll.
  private func sendSecondaryClick(at point: MirrorGeometry.Point) {
    guard let picture, let stroke = twoFingerLease,
      let raw = frameFraction(at: point, picture: picture),
      MirrorGeometry.isInsideFrame(raw)
    else { return }
    let frac = MirrorGeometry.clampToFrame(raw, picture: picture)
    notePointerPress("rightDown")
    stroke.send(MirrorInput.pointer(action: "rightDown", x: frac.x, y: frac.y))
    stroke.send(MirrorInput.pointer(action: "rightUp", x: frac.x, y: frac.y))
    touchFeedback.secondaryTap(at: frac)
    stroke.end()
    twoFingerLease = nil
  }

  // MARK: - Touchpad (relative pointer over the same absolute events)

  /// The session's mode changed: no gesture crosses it, and a pressed button
  /// is balanced once. Returning to Direct Touch drops the interpreter, so a
  /// later Touchpad seeds from its first valid point.
  func inputModeChanged() {
    MainActor.assumeIsolated {
      cancelHardwareInput()
      doubleTap.cancel()
      if strokeMode != .none && strokeMode != .cancelled { cancelStroke() }
      discardTrackpad()
      touchFeedback.clear()
      if session.inputMode == .directTouch { trackpad = MirrorTrackpadInterpreter() }
    }
  }

  /// Touchpad needs the live armed grant and a picture to map into. The
  /// session's mode is already Direct Touch whenever either is gone; this
  /// repeats the check at the touch, where the grant can change mid-stroke.
  private var canStartTrackpad: Bool {
    session.inputMode == .touchpad && mayControlStroke && session.controlInputArmed
  }

  /// Consumes the touches when it owns them; false lets the direct path run.
  private func trackpadBegan(time: TimeInterval) -> Bool {
    switch activeTouches.count {
    case 1:
      guard !trackpadActive, canStartTrackpad, let picture,
        let touch = activeTouches.keys.first,
        let lease = session.beginControlStroke(
          from: self, registration: callbackRegistration)
      else { return false }
      trackpadActive = true
      trackpadLease = lease
      sendTrackpad(trackpad.begin(
        raw: frameFraction(at: point(touch), picture: picture), picture: picture, time: time))
      scheduleTrackpadHold()
      return true
    case 2 where trackpadActive:
      guard let picture else { return true }
      cancelTrackpadHold()
      let points = trackpadPoints()
      sendTrackpad(trackpad.secondDown(
        first: points.first, second: points.second, picture: picture, time: time))
      return true
    case 3... where trackpadActive:
      discardTrackpad()
      return true
    default:
      return false
    }
  }

  private func trackpadMoved(_ touches: Set<UITouch>) {
    guard let picture else { return }
    let time = touches.first?.timestamp ?? 0
    switch activeTouches.count {
    case 1:
      guard let touch = activeTouches.keys.first else { return }
      sendTrackpad(trackpad.move(
        raw: frameFraction(at: point(touch), picture: picture), picture: picture, time: time))
    case 2:
      let points = trackpadPoints()
      sendTrackpad(trackpad.secondMove(first: points.first, second: points.second))
    default:
      break
    }
  }

  private func trackpadEnded(lifted: MirrorGeometry.Point?, time: TimeInterval) {
    cancelTrackpadHold()
    guard activeTouches.isEmpty else {
      if activeTouches.count == 1 { trackpad.partialLift() }
      return
    }
    let raw = lifted.flatMap { at in
      picture.flatMap { frameFraction(at: at, picture: $0) }
    }
    sendTrackpad(trackpad.end(raw: raw, picture: picture, time: time))
    hideAim()
    trackpadLease = nil
    trackpadActive = false
  }

  /// Both fingers in frame fractions: the midpoint drives scroll, and each
  /// finger's own travel from its own start disqualifies a two-finger tap.
  private func trackpadPoints() -> (first: MirrorGeometry.Point?, second: MirrorGeometry.Point?) {
    guard let picture else { return (nil, nil) }
    let points = activeTouches.keys.prefix(2).map {
      frameFraction(at: point($0), picture: picture)
    }
    return (points.first ?? nil, points.count > 1 ? points[1] : nil)
  }

  private func scheduleTrackpadHold() {
    cancelTrackpadHold()
    trackpadHold = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
      guard let self, self.trackpadActive, self.activeTouches.count == 1,
        let picture = self.picture
      else { return }
      self.sendTrackpad(self.trackpad.hold(picture: picture))
    }
  }

  private func cancelTrackpadHold() {
    trackpadHold?.invalidate()
    trackpadHold = nil
  }

  /// Drop the stroke; a pressed button is balanced once. Fingers still down
  /// stay latched through the existing `.cancelled` stroke.
  private func discardTrackpad() {
    cancelTrackpadHold()
    doubleTap.cancel()
    sendTrackpad(trackpad.cancel())
    hideAim(immediate: true)
    trackpadLease = nil
    trackpadActive = false
    if !activeTouches.isEmpty && strokeMode != .cancelled { strokeMode = .cancelled }
  }

  private func sendTrackpad(_ events: [MirrorTrackpadEvent]) {
    guard let lease = trackpadLease else { return }
    // Only a stationary tap produces a paired down/up in one batch.
    let tap = events.count == 2 && events.first.map {
      if case .pointer("leftDown", _) = $0 { return true }
      return false
    } == true
    for event in events {
      switch event {
      case let .pointer(action, fraction):
        showAim(fraction)
        notePointerPress(action)
        lease.send(MirrorInput.pointer(action: action, x: fraction.x, y: fraction.y),
          tapRelease: tap && action == "leftUp")
      case let .scroll(x, y, dx, dy):
        lease.send(MirrorInput.scroll(x: x, y: y, dx: dx, dy: dy))
      }
    }
  }

  /// Cancel whichever input path owns the stroke: the Touchpad balances its
  /// own press; Direct Touch restores its rollback.
  private func cancelLiveStroke() {
    if trackpadActive { discardTrackpad() } else { cancelStroke() }
  }

  /// Local pan, clamped to this device's drawing. Never a Mac message.
  private func panBy(_ delta: MirrorGeometry.Point) {
    guard let picture, MirrorGeometry.isDrawable(pane: pane, picture: picture) else { return }
    let fitted = MirrorGeometry.fittedSize(pane: pane, picture: picture)
    let drawing = appliedDrawing(picture)
    pan = MirrorGeometry.clampPan(
      MirrorGeometry.Point(x: drawing.pan.x + delta.x, y: drawing.pan.y + delta.y),
      limits: MirrorGeometry.panLimits(pane: pane, fitted: fitted, zoom: drawing.zoom))
    sendViewportChangeThrottled()
  }

  /// Synchronously takes the held pointer's release, if any, as a wire
  /// payload. `connect` captures this together with the epoch bump, before
  /// any suspension, so an overlapping replacement cannot miss it. The press
  /// clears here; the matching release moment is the only other place.
  func capturePointerRelease() -> Data? {
    cancelHoldTimer()
    touchFeedback.clear()
    pendingFraction = nil
    pendingStroke?.end()
    pendingStroke = nil
    guard let stroke = strokeLease, let frac = press.release(nil, picture: picture) else { return nil }
    strokeLease = nil
    return MirrorInput.pointer(action: "leftUp", x: frac.x, y: frac.y)
      .payload(scopedWindowSwitch: stroke.lease.controlScope)
  }

  // MARK: - Control surface and keyboard (331 control; merge block)

  /// The session changed its control state. Anything buffered belongs to the
  /// old lease and is dropped; an open press is released once (the host also
  /// releases on revocation).
  private func controlChanged() {
    if let owner = textSelectionOwner {
      textSelectionOwner = nil
      liveSurface?.endTextSelection(session.ownerEpoch == owner ? .controlChanged : .ownerChanged)
    }
    defer { listenForKeys() }
    guard !session.controlInputArmed else { return }
    cancelHardwareInput()
    mayControlStroke = false
    doubleTap.cancel()
    discardTrackpad()
    pendingFraction = nil
    twoFingerTap = nil
    cancelHoldTimer()
    if press.isDown { releasePointer(at: nil) }
    pendingStroke?.end()
    pendingStroke = nil
    twoFingerLease?.end()
    twoFingerLease = nil
    scrollRemote = false
    strokeLease = nil
    panAnchor = nil
    panCandidate = nil
    touchFeedback.clear()
    hideKeyboard()
  }

  /// Called by the session when input is revoked or the view is retired.
  func clearControlInput() {
    endTextSelection(.controlChanged)
    cancelHardwareInput()
    hideAim(immediate: true)
    mayControlStroke = false
    doubleTap.cancel()
    discardTrackpad()
    pendingFraction = nil
    twoFingerTap = nil
    cancelHoldTimer()
    _ = press.release(nil)
    pendingStroke?.end()
    pendingStroke = nil
    twoFingerLease?.end()
    twoFingerLease = nil
    scrollRemote = false
    strokeLease = nil
    panAnchor = nil
    panCandidate = nil
    touchFeedback.clear()
    hideKeyboard()
  }

  /// Freezes the picture for Select text. Refused while a touch stroke is
  /// live: the still owns the surface, and no half-sent gesture may cross it.
  @discardableResult
  func beginTextSelection() -> Bool {
    guard activeTouches.isEmpty, textSelectionOwner == nil,
      let surface = liveSurface, surface.isIntendedHost(self), !surface.isSelectingText
    else { return false }
    // The keyboard is a Mac input path: it is retired before the still takes
    // the keys, never after.
    hideKeyboard()
    // Nothing of the old gesture may draw over the frozen frame.
    hideAim(immediate: true)
    touchFeedback.clear()
    hideMacCursor()
    pointerInteraction.invalidate()
    guard surface.beginTextSelection() else { return false }
    textSelectionOwner = session.ownerEpoch
    onTextSelectionChange(["selecting": true])
    return true
  }

  private func endTextSelection(_ reason: MirrorTextSelectionEnd) {
    textSelectionOwner = nil
    liveSurface?.endTextSelection(reason)
    pointerRegionChanged()
  }

  /// The keyboard bridge: shown only for an armed control view, hidden and
  /// discarded everywhere else. One bridge and one captured lease per
  /// lifetime, so a late callback can never resolve against a newer grant.
  /// Returns whether the requested state is actually held.
  @discardableResult
  func setControlKeyboard(_ visible: Bool) -> Bool {
    if !activeTouches.isEmpty { cancelStroke() }
    guard visible else {
      // Hiding is always a blur or revoke: marked text is discarded, never
      // committed later against a different lease.
      hideKeyboard()
      return true
    }
    guard session.controlInputArmed, window != nil else { return false }
    if keyboardBridge == nil {
      guard let stroke = session.beginKeyboardStroke(from: self, registration: callbackRegistration) else { return false }
      keyboardStroke = stroke
      let generation = keyboardGeneration
      let bridge = MirrorKeyboardBridge(host: self, send: { [weak self] events in
        self?.sendKeyboard(events, generation: generation, committed: false)
      }, sendCommitted: { [weak self] events in
        self?.sendKeyboard(events, generation: generation, committed: true)
      })
      bridge.onPresses = { [weak self] presses, phase in self?.notePresses(presses, phase: phase) }
      bridge.onResign = { [weak self] in self?.keyboardResigned(generation: generation) }
      bridge.onNotice = { [weak self] message in self?.onNotice(["message": message]) }
      keyboardBridge = bridge
    }
    guard keyboardBridge?.show() == true else {
      // No responder: no keyboard outlives its authority, and the failure is
      // reported rather than resolved as success.
      hideKeyboard()
      return false
    }
    return true
  }

  /// One HID key tap (down then up) through the keyboard stroke path: the same
  /// lease, generation and wire event a hardware key uses, carrying the sticky
  /// modifier bits. False when no stroke may start now, the usage is outside
  /// the command set or the modifier field is outside its mask. It changes no
  /// keyboard state and never asks the Mac for control.
  func tapHIDKey(_ hidUsage: UInt32, modifiers: UInt32 = 0) -> Bool {
    guard MirrorHID.admitsKey(hidUsage, modifiers: modifiers) else { return false }
    guard let stroke = session.beginKeyboardStroke(from: self, registration: callbackRegistration)
    else { return false }
    stroke.send(.key(hidUsage: hidUsage, down: true, modifiers: modifiers))
    stroke.send(.key(hidUsage: hidUsage, down: false, modifiers: modifiers))
    stroke.end()
    return true
  }

  /// The system dismissed the keyboard or focus moved elsewhere. Only the
  /// live keyboard lifetime may act; a late callback from an older one is
  /// ignored.
  private func keyboardResigned(generation: UInt64) {
    guard generation == keyboardGeneration else { return }
    hideKeyboard()
    if let registration = callbackRegistration, session.viewCallbackOwner == registration {
      session.keyboardResigned()
    }
  }

  /// Retire one keyboard lifetime. Held keys are balanced first, under the
  /// epoch that carried their downs; the session generation is retired next,
  /// so every queued key write from this lifetime fails at commit except the
  /// one up each committed down still owes; then the composition, local
  /// callbacks and captured stroke are dropped.
  private func hideKeyboard() {
    guard keyboardBridge != nil || keyboardStroke != nil else { return }
    keyboardBridge?.releaseHeldKeys()
    if let registration = callbackRegistration, session.viewCallbackOwner == registration {
      session.retireKeyboardGeneration()
    }
    keyboardBridge?.discard()
    keyboardStroke?.end()
    keyboardStroke = nil
    keyboardGeneration &+= 1
    keyboardBridge = nil
    if let registration = callbackRegistration, session.viewCallbackOwner == registration {
      session.keyboardEnded()
    }
  }

  /// Drop this view's keyboard without retiring the session's live lifetime:
  /// a superseded presentation still balances what it sent, but the newer
  /// presentation's generation is not its to bump.
  private func discardKeyboard() {
    keyboardBridge?.releaseHeldKeys()
    keyboardBridge?.discard()
    keyboardStroke?.end()
    keyboardStroke = nil
    keyboardGeneration &+= 1
    keyboardBridge = nil
  }

  /// One keystroke is one stroke: text, or a key pair in order, under the
  /// lease captured when the keyboard was shown. Committed text takes the
  /// session's paced queue; a lone key edge keeps its immediate write.
  private func sendKeyboard(_ events: [MirrorInput], generation: UInt64, committed: Bool = false) {
    guard generation == keyboardGeneration, let stroke = keyboardStroke, !events.isEmpty
    else { return }
    if committed {
      stroke.send(committedText: events)
    } else {
      for event in events { stroke.send(event) }
    }
  }

  /// A pointer press moves the Mac's caret, so the keyboard's kept text
  /// context is no longer the Mac's end and may not be deleted from.
  private func notePointerPress(_ action: String) {
    guard action.hasSuffix("Down") else { return }
    keyboardBridge?.forgetTail()
  }

  private func cancelHoldTimer() {
    holdTimer?.invalidate()
    holdTimer = nil
  }
}

// MARK: - Dropping files

extension AppShareMirrorView: UIDropInteractionDelegate {
  func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
    MirrorDrop.canHandle(session.items.map { $0.itemProvider.registeredTypeIdentifiers })
  }

  func dropInteraction(
    _ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession
  ) -> UIDropProposal {
    MainActor.assumeIsolated {
      let file = MirrorDrop.canHandle(session.items.map { $0.itemProvider.registeredTypeIdentifiers })
      // One drop at a time: a second drag waits for the first copy to settle.
      let copy = MirrorDrop.allowsCopy(file: file, attached: window != nil) && dropReceiver == nil
      return UIDropProposal(operation: copy ? .copy : .forbidden)
    }
  }

  func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
    MainActor.assumeIsolated {
      guard dropReceiver == nil else { return }
      let providers = session.items.map(\.itemProvider)
      guard
        let receiver = MirrorDropReceiver(
          providers: providers,
          completion: { [weak self] owner, added, refused in
            guard let self else { return }
            self.dropReceiver = nil
            self.onDropFiles(["owner": owner, "added": added, "refused": refused])
          })
      else { return }
      dropReceiver = receiver
      receiver.start()
    }
  }
}

/// Copies the file items of one drop into a fresh send run and reports its
/// owner. Every item is adopted once by the same store the picker fills; the
/// run is parked in HomeFileCenter until the send screen opens it, and a close
/// discards it. Text items are never loaded.
@MainActor
final class MirrorDropReceiver {
  private let owner: Int
  private let store: HomeFilePickStore
  private let files: [(provider: NSItemProvider, type: String)]
  private let completion: (Int, Int, Int) -> Void
  private var settled = 0
  private var added = 0
  private var refused = 0
  private var finished = false

  init?(providers: [NSItemProvider], completion: @escaping (Int, Int, Int) -> Void) {
    var files: [(provider: NSItemProvider, type: String)] = []
    for provider in providers {
      guard let type = MirrorDrop.fileType(in: provider.registeredTypeIdentifiers) else { continue }
      files.append((provider, type))
    }
    guard !files.isEmpty else { return nil }
    let kept = Array(files.prefix(HomeFilesLimits.maxFiles))
    self.files = kept
    self.refused = files.count - kept.count
    self.completion = completion
    let owner = HomeFileCenter.shared.mintOwner()
    self.owner = owner
    self.store = HomeFilePickStore(owner: String(owner))
  }

  func start() {
    for file in files { load(file.provider, type: file.type, store: store) }
  }

  private func load(_ provider: NSItemProvider, type: String, store: HomeFilePickStore) {
    if type == UTType.fileURL.identifier {
      _ = provider.loadObject(ofClass: URL.self) { [weak self] url, _ in
        guard let self else { return }
        guard let url, url.isFileURL else {
          Task { @MainActor in self.settle(kept: false) }
          return
        }
        // The provider's file may be cloud-backed: read it under its security
        // scope, coordinated, off the main thread.
        let scoped = url.startAccessingSecurityScopedResource()
        DispatchQueue.global(qos: .utility).async {
          let coordinator = NSFileCoordinator()
          var adopted = false
          var error: NSError?
          coordinator.coordinate(readingItemAt: url, options: [], error: &error) { readURL in
            if case .success = store.adopt(
              source: readURL, suggestedName: url.lastPathComponent, cancel: { store.isClosed })
            {
              adopted = true
            }
          }
          if scoped { url.stopAccessingSecurityScopedResource() }
          let kept = adopted
          Task { @MainActor in self.settle(kept: kept) }
        }
      }
    } else {
      let suggested = provider.suggestedName
      _ = provider.loadFileRepresentation(forTypeIdentifier: type) { [weak self] url, _ in
        guard let self else { return }
        // The provider's URL lives only inside this callback: copy it now.
        guard let url,
          case .success = store.adopt(
            source: url, suggestedName: suggested ?? url.lastPathComponent,
            cancel: { store.isClosed })
        else {
          Task { @MainActor in self.settle(kept: false) }
          return
        }
        Task { @MainActor in self.settle(kept: true) }
      }
    }
  }

  private func settle(kept: Bool) {
    guard !finished else { return }
    settled += 1
    if kept { added += 1 } else { refused += 1 }
    guard settled == files.count else { return }
    finished = true
    if added > 0 {
      HomeFileCenter.shared.stage(owner: owner, picks: store)
    } else {
      store.close()
    }
    completion(owner, added, refused)
  }
}

extension AppShareMirrorView: UIPointerInteractionDelegate {
  /// The Mac's pointer replaces the system one only over the drawn picture,
  /// and only when a Mac shape can be drawn: the bar, the letterbox and Select
  /// text keep the iPad pointer.
  func pointerInteraction(
    _ interaction: UIPointerInteraction, regionFor request: UIPointerRegionRequest,
    defaultRegion: UIPointerRegion
  ) -> UIPointerRegion? {
    guard macCursor != nil, liveSurface?.isSelectingText != true,
      let frame = pictureFrame, frame.contains(request.location)
    else { return nil }
    return UIPointerRegion(rect: frame, identifier: Self.picturePointerRegion as NSString)
  }

  func pointerInteraction(
    _ interaction: UIPointerInteraction, styleFor region: UIPointerRegion
  ) -> UIPointerStyle? {
    // UIKit also asks for the default region, which covers the whole view:
    // hiding the pointer there would take it from the bar and the letterbox,
    // where no Mac cursor is drawn.
    guard region.identifier as? String == Self.picturePointerRegion, macCursor != nil,
      liveSurface?.isSelectingText != true
    else { return nil }
    return UIPointerStyle.hidden()
  }
}

/// One connection at a time, one mirror view attached to it at a time (§2).
@MainActor
final class MirrorSessionStore {
  static let shared = MirrorSessionStore()
  let session = MirrorSession(viewOnly: true)
  let home: MirrorHomeBinding?
  var moduleOwner: UUID?

  private init() {
    home = MirrorHomeBinding.install(
      session: session, info: Bundle.main.infoDictionary ?? [:], device: UIDevice.current.model,
      dial: MirrorHomeBinding.dial)
  }
}
