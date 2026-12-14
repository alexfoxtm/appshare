import ExpoModulesCore
import UIKit

/// The native view that draws the picture and takes touches (§4.4). Its
/// bounds are the pane. A zoom scroll view between this view and the picture
/// owns the two-finger pinch: the base scale (Fit/Fill) is the zooming view's
/// size and the gesture factor is its `zoomScale`, so a pinch can never
/// change the mode. JavaScript is not in the gesture loop, it hears the
/// result in `onViewportChange`.
///
/// Touches: one finger is the Mac's (tap, hold, drag). Two fingers are a
/// pinch when their spacing changes, and the Mac's scroll when their midpoint
/// moves — decided once per stroke, and a sample that does not clearly say
/// which waits instead of locking the wrong one. The stroke stays classified
/// until the last finger lifts. Three fingers cancel the pinch, put the zoom
/// back where the stroke found it, and stay latched until every finger lifts.
/// Every touch that goes to the Mac is mapped back through the zoom and pan
/// first.
final class AppShareMirrorView: ExpoView, UIScrollViewDelegate {
  enum ShareTarget: String {
    case screen, window
  }

  let onViewportChange = EventDispatcher()
  let onPictureReady = EventDispatcher()

  var startAt: String = "fit" {
    didSet { if startAt != "fit" && startAt != "cover" { startAt = "fit" } }
  }
  var pinchEnabled = true {
    didSet { updatePinchRecognizer() }
  }
  /// The wanted frame-rate cap; zero follows the display.
  var maxFrameRate = 0

  private var pane = MirrorGeometry.Size.zero
  private var picture: MirrorGeometry.Size?
  private var target: ShareTarget = .screen
  /// The base scale is a mode, never a reading of the zoom. It is the size of
  /// the scroll view's zooming view, so the gesture factor cannot change it.
  private var base: BaseScale = .fit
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
  private var strokeMidpoint: MirrorGeometry.Point = .zero
  private var lastMidpoint: MirrorGeometry.Point = .zero
  /// The scroll stroke's previous sample.
  private var lastSpacing: Double = 0
  /// The two-finger classification of the current stroke; nil outside one.
  private var twoFinger: MirrorTwoFingerGesture?
  /// The JS event cadence only: the scroll view applies the transform.
  private let emitCadence = MirrorEmitCadence()
  private var holdTimer: Timer?
  private var holdFired = false
  private var downPoint = MirrorGeometry.Point.zero
  private var press = MirrorPress()
  private var scrollInFrame = false

  // Touchpad mode (relative pointer): the pure interpreter owns the cursor
  // and the button bookkeeping; this view owns the hold timer and the lease.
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
  private var mayControlStroke = false
  private var twoFingerTap: MirrorGeometry.Point?
  private var keyboardBridge: MirrorKeyboardBridge?
  private var keyboardStroke: MirrorControlStroke?
  private var keyboardGeneration: UInt64 = 0

  private enum StrokeMode { case none, pointer, pinch, scroll, cancelled }
  /// The base scale: 1 (Fit) or the cover (Fill).
  private enum BaseScale { case fit, fill }

  /// UIKit exposes no scaled touch slop. 8 pt is what the pointer path already
  /// used for its drag test, and it matches Android's one slop (8 dp).
  private static let touchSlop = 8.0

  private weak var liveSurface: MirrorPictureSurface?
  private weak var liveSession: MirrorSession?
  private var callbackRegistration: UUID?

  /// The pinch's owner and the carrier of the gesture scale and the pan. The
  /// picture surface is its zooming view.
  private lazy var zoomScroll: MirrorZoomScrollView = {
    let scroll = MirrorZoomScrollView()
    scroll.delegate = self
    scroll.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    return scroll
  }()
  /// Programmatic geometry writes must never re-enter the gesture path.
  private var suppressZoomCallbacks = false
  /// The scroll view is zooming: the stroke is the pinch's until it ends.
  private var zoomActive = false
  /// Where the stroke found the scroll view, for the three-finger rollback.
  private var zoomBaseline: (scale: CGFloat, offset: CGPoint)?
  /// The pinch recognizer was switched off for this stroke and may only be
  /// restored when every finger lifts.
  private var pinchHeldDisabled = false

  func prepareLiveHost(_ surface: MirrorPictureSurface, session: MirrorSession) {
    if liveSession !== session { detach() }
    liveSurface = surface
    liveSession = session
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

  // MARK: - Attach

  func attach() {
    MainActor.assumeIsolated {
      ensureZoomScroll()
      guard canAttachToSession else { return }
      // Two contacts must both reach this view so a second finger can
      // cancel a pending tap instead of being swallowed by UIKit.
      isMultipleTouchEnabled = true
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
      session.canPresentControl = { [weak self, weak session] in
        guard let self, let session, self.callbackRegistration == registration,
          session.viewCallbackOwner == registration, session.liveViewHost === self,
          let surface = self.liveSurface else { return false }
        return surface.canAcceptControl(for: self)
      }
      session.onControlChanged = { [weak self] in self?.controlChanged() }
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
      // Whatever this view still holds dies with it: the gesture, the hold
      // timer, the trailing delivery and the keyboard. A committed press is
      // balanced once; nothing new is sent.
      let registration = callbackRegistration
      let owned = registration != nil && session.viewCallbackOwner == registration
      mayControlStroke = false
      discardGesture(balancePress: true)
      activeTouches.removeAll()
      strokeMode = .none
      trackpad = MirrorTrackpadInterpreter()
      // The drawing itself survives a detach: a view leaving the window and
      // coming back keeps its mode, zoom and pan, as it always has.
      restorePinchRecognizer()
      if owned {
        hideKeyboard()
        // Clear the shared callbacks only while this view still owns them: a
        // view superseded by a later attach leaves that registration alone.
        session.onFirstFrame = nil
        session.onPictureSizeChanged = nil
        session.onShareEnded = nil
        session.onCapturePointerRelease = nil
        session.onControlChanged = nil
        session.canPresentControl = nil
        session.controlViewDetached(registration)
        session.viewCallbackOwner = nil
      } else {
        // A superseded view drops only its own keyboard and stroke; the live
        // presentation's keyboard generation is not its to retire.
        discardKeyboard()
      }
      callbackRegistration = nil
    }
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
      // Discarded when the share ended or was replaced while this callback was
      // queued, or when the view is not attached: the session no longer holds
      // this frame, or nobody can see it.
      guard session.lastFrame?.id == id else { return }
      guard window != nil else { return }
      guard MirrorGeometry.isDrawable(pane: pane, picture: size) else { return }
      // A new share replaces the drawing: nothing buffered for the old one
      // may survive into it.
      discardGesture(balancePress: true)
      trackpad = MirrorTrackpadInterpreter()
      appliedFrameId = id
      self.picture = size
      self.target = target
      let cover = MirrorGeometry.coverZoom(pane: pane, picture: size)
      // A window share always starts at fit and ignores `startAt`; a screen
      // share starts at `startAt`. Read once here, never on rotation (§5.5).
      base = target == .window || startAt == "fit" ? .fit : .fill
      lastDrawable = LastDrawable(pane: pane, cover: cover)
      gesture = "idle"
      configureZoom(zoom: base == .fill ? cover : MirrorGeometry.minZoom, pan: .zero)
      sendViewportChange()
      onPictureReady(["picture": ["width": size.width, "height": size.height]])
    }
  }

  /// A later frame of the same share changed size (§5.5): the current zoom
  /// and pan are kept under the new range. The new size is published with
  /// the viewport; readiness is not replayed. Any buffered touch belonged to
  /// the old rectangle and is invalidated.
  func applyPictureSizeChanged(id: Int, size: MirrorGeometry.Size) {
    MainActor.assumeIsolated {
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
      updateViewportGeometry(
        pane: pane, picture: size, oldCover: oldCover, oldPane: pane, oldPicture: current)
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
    discardGesture(balancePress: true)
    hideKeyboard()
    activeTouches.removeAll()
    strokeMode = .none
    trackpad = MirrorTrackpadInterpreter()
    picture = nil
    appliedFrameId = -1
    lastDrawable = nil
    gesture = "idle"
    resetZoomScroll()
    restorePinchRecognizer()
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
    let (cover, ceiling, clamped, fitted, settledPan, rect) = drawing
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
      // The mode, not an equality of numbers: a pinch past the cover is
      // still Fit unless Fill was chosen (§6).
      "isCover": base == .fill,
      // No threshold in it: the pan limits at zoom 1 are zero on both axes,
      // so `zoom > 1` covers every moved picture too (§4.4).
      "fitAvailable": clamped > MirrorGeometry.minZoom,
      "gesture": gesture,
    ]
  }

  private func pictureDrawing(_ picture: MirrorGeometry.Size) -> (
    cover: Double, ceiling: Double, zoom: Double, fitted: MirrorGeometry.Size, pan: MirrorGeometry.Point, rect: MirrorGeometry.Rect
  ) {
    let cover = MirrorGeometry.coverZoom(pane: pane, picture: picture)
    let ceiling = MirrorGeometry.maxZoom(coverZoom: cover)
    // The drawing is two independent factors: the base (a mode) and the
    // scroll view's gesture scale.
    let zoom = MirrorGeometry.clampZoom(
      (base == .fill ? cover : 1) * Double(zoomScroll.zoomScale), maxZoom: ceiling)
    let fitted = MirrorGeometry.fittedSize(pane: pane, picture: picture)
    let width = fitted.width * zoom
    let height = fitted.height * zoom
    let settledPan = zoom == MirrorGeometry.minZoom
      ? MirrorGeometry.Point.zero
      : MirrorGeometry.clampPan(
        MirrorZoomMapping.pan(
          contentOffset: MirrorGeometry.Point(
            x: Double(zoomScroll.contentOffset.x), y: Double(zoomScroll.contentOffset.y)),
          drawn: MirrorGeometry.Size(width: width, height: height), pane: pane),
        limits: MirrorGeometry.panLimits(pane: pane, fitted: fitted, zoom: zoom))
    let rect = MirrorGeometry.Rect(
      x: (pane.width - width) / 2 + settledPan.x,
      y: (pane.height - height) / 2 + settledPan.y,
      width: width, height: height)
    return (cover, ceiling, zoom, fitted, settledPan, rect)
  }

  /// Re-read the scroll view into the mirror's drawing. Used when the surface
  /// mounts: during a pinch the scroll view is mid-transform and must not be
  /// written from here.
  func syncZoomSurface() {
    guard !zoomActive else { return }
    guard let picture, MirrorGeometry.isDrawable(pane: pane, picture: picture) else {
      layoutEmptyZoomScroll()
      return
    }
    let drawing = pictureDrawing(picture)
    configureZoom(zoom: drawing.zoom, pan: drawing.pan)
  }

  private func emitViewportChange() {
    onViewportChange(currentViewport())
  }

  private func sendViewportChange() {
    emitViewportChange()
  }

  /// Intermediate pinch and pan moves: the scroll view applies its own
  /// transform every frame, so only the JavaScript viewport event goes out at
  /// most 30 times a second (§4.4), with one trailing delivery of the latest
  /// state so the newest move is never dropped. Classification and settle
  /// events stay immediate.
  private var trailingWork: DispatchWorkItem?

  private func sendViewportChangeThrottled() {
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
    base = .fit
    gesture = "idle"
    configureZoom(zoom: MirrorGeometry.minZoom, pan: .zero)
    sendViewportChange()
    return currentViewport()
  }

  func setZoom(_ zoom: Double, anchor: MirrorGeometry.Point?, animated: Bool) throws -> [String: Any] {
    guard let picture, MirrorGeometry.isDrawable(pane: pane, picture: picture) else {
      throw MirrorModuleError.noPicture
    }
    // The rollback snapshot is live even before classification and during scroll.
    guard activeTouches.isEmpty else { return currentViewport() }
    let ceiling = MirrorGeometry.maxZoom(coverZoom: coverZoom)
    let current = pictureDrawing(picture)
    // The base is the gesture's floor: from Fill a command cannot go under
    // cover, and Fit is the way back (§6).
    let target = Swift.max(MirrorGeometry.clampZoom(zoom, maxZoom: ceiling), baseScale(picture))
    let fitted = MirrorGeometry.fittedSize(pane: pane, picture: picture)
    let at = anchor ?? MirrorGeometry.Point(x: pane.width / 2, y: pane.height / 2)
    // A set about an anchor is a pinch whose midpoint never moved (§5.4).
    let step = MirrorGeometry.pinchStep(
      zoom: current.zoom, pan: current.pan, pane: pane, fitted: fitted, maxZoom: ceiling,
      from: at, to: at, factor: target / current.zoom)
    configureZoom(zoom: step.zoom, pan: step.pan)
    sendViewportChange()
    return currentViewport()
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
        surface.window != nil, hostsSurface(surface), !surface.isHidden, surface.alpha > 0.01
      else { throw MirrorModuleError.noPicture }
    }
    let cover = MirrorGeometry.coverZoom(pane: pane, picture: picture)
    let current = pictureDrawing(picture)
    let fitted = MirrorGeometry.fittedSize(pane: pane, picture: picture)
    let at = MirrorGeometry.Point(x: pane.width / 2, y: pane.height / 2)
    let step = MirrorGeometry.pinchStep(
      zoom: current.zoom, pan: current.pan, pane: pane, fitted: fitted,
      maxZoom: MirrorGeometry.maxZoom(coverZoom: cover), from: at, to: at,
      factor: cover / current.zoom)
    // The base moves and the gesture restarts at 1: a base change establishes
    // a new reference, it does not multiply the old gesture (§6).
    base = .fill
    configureZoom(zoom: cover, pan: step.pan)
    sendViewportChange()
    return currentViewport()
  }

  func zoomBy(_ factor: Double, anchor: MirrorGeometry.Point?, animated: Bool) throws -> [String: Any] {
    guard let picture else { throw MirrorModuleError.noPicture }
    return try setZoom(pictureDrawing(picture).zoom * factor, anchor: anchor, animated: animated)
  }

  // MARK: - Layout (§5.5)

  override func layoutSubviews() {
    super.layoutSubviews()
    MainActor.assumeIsolated {
      ensureZoomScroll()
      zoomScroll.frame = bounds
      guard canAttachToSession else { return }
      let previous = pane
      syncPane(publishForHost: false)
      // A layout or keyboard resize invalidates an in-flight stroke: its
      // cached fractions belong to the old drawing.
      if pane != previous, !activeTouches.isEmpty { cancelLiveStroke() }
      liveSurface?.reevaluateReady()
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
      session.paneDidChange(next, fps: preferredFPS, localCursor: true)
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
    updateViewportGeometry(
      pane: next, picture: picture, oldCover: oldCover, oldPane: scalePane, oldPicture: picture)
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
    oldCover: Double?, oldPane: MirrorGeometry.Size, oldPicture: MirrorGeometry.Size
  ) {
    // Read the old drawing under the old pane and picture first: the offset
    // is the scroll view's, the pan is the model's re-reading of it.
    let offset = MirrorGeometry.Point(
      x: Double(zoomScroll.contentOffset.x), y: Double(zoomScroll.contentOffset.y))
    let gestureScale = Double(zoomScroll.zoomScale)
    let oldFitted = MirrorGeometry.fittedSize(pane: oldPane, picture: oldPicture)
    let oldBase = base == .fill ? (oldCover ?? 1) : 1
    let oldZoom = oldBase * gestureScale
    let oldDrawn = MirrorGeometry.Size(
      width: oldFitted.width * oldZoom, height: oldFitted.height * oldZoom)
    let oldPan = MirrorZoomMapping.pan(contentOffset: offset, drawn: oldDrawn, pane: oldPane)
    // A live native zoom belongs to the old content: end it before the scroll
    // view's geometry is rewritten (§5.11).
    endZoomForReconfiguration()
    let resolved = resolveGeometry(
      zoom: oldZoom, pan: oldPan, pane: pane, picture: picture, oldCover: oldCover, oldPane: oldPane)
    configureZoom(zoom: resolved.zoom, pan: resolved.pan)
    // The stroke, if any, is latched now; its rollback point becomes the
    // re-resolved drawing it would have been restored to.
    if !activeTouches.isEmpty, strokeMode != .cancelled {
      zoomBaseline = (zoomScroll.zoomScale, zoomScroll.contentOffset)
    }
    lastDrawable = LastDrawable(pane: pane, cover: MirrorGeometry.coverZoom(pane: pane, picture: picture))
  }

  /// §5.5 for a new pane, a new picture, or both. Fit first: a view at zoom
  /// 1 stays fitted, even when the shapes matched and zoom 1 was also the
  /// cover. Cover only from above fit. Anything else keeps its value, held
  /// to the new range. The pan scales with the pane and is held to the new
  /// limits.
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

  /// The display's own maximum, capped by the person's choice when they set one.
  private var preferredFPS: Int {
    let displayMaximum: Int
    if #available(iOS 15.0, *) {
      displayMaximum = window?.screen.maximumFramesPerSecond ?? 60
    } else {
      displayMaximum = 60
    }
    return maxFrameRate > 0 ? min(displayMaximum, maxFrameRate) : displayMaximum
  }

  // MARK: - The zoom scroll view (the pinch's owner, the drawing's carrier)

  /// The base scale of the current mode: 1 for Fit, the cover for Fill.
  private func baseScale(_ picture: MirrorGeometry.Size) -> Double {
    base == .fill ? MirrorGeometry.coverZoom(pane: pane, picture: picture) : 1
  }

  private func ensureZoomScroll() {
    guard zoomScroll.superview !== self else { return }
    zoomScroll.frame = bounds
    insertSubview(zoomScroll, at: 0)
    updatePinchRecognizer()
  }

  /// Mount the picture surface as the scroll view's zooming view. It is the
  /// only content view, so the scroll view's content size is the picture's.
  func mountSurface(_ surface: MirrorPictureSurface) {
    ensureZoomScroll()
    if surface.superview !== zoomScroll {
      surface.frame = zoomScroll.bounds
      zoomScroll.addSubview(surface)
    }
  }

  /// Whether this view's zoom scroll view is the surface's direct ancestor.
  func hostsSurface(_ surface: MirrorPictureSurface) -> Bool {
    surface.superview === zoomScroll && zoomScroll.superview === self
  }

  private func withoutZoomCallbacks(_ work: () -> Void) {
    let previous = suppressZoomCallbacks
    suppressZoomCallbacks = true
    work()
    suppressZoomCallbacks = previous
  }

  /// The transactional geometry write (§3.5): the base scale is the zooming
  /// view's size, the gesture factor is `zoomScale`, and the pan is the
  /// content offset. Callbacks are suppressed; the caller emits.
  private func configureZoom(zoom: Double, pan: MirrorGeometry.Point) {
    guard let picture, MirrorGeometry.isDrawable(pane: pane, picture: picture) else { return }
    let fitted = MirrorGeometry.fittedSize(pane: pane, picture: picture)
    let cover = MirrorGeometry.coverZoom(pane: pane, picture: picture)
    let ceiling = MirrorGeometry.maxZoom(coverZoom: cover)
    let baseValue = base == .fill ? cover : 1
    let gestureScale = min(max(zoom / baseValue, 1), ceiling / baseValue)
    let drawn = MirrorGeometry.Size(
      width: fitted.width * baseValue * gestureScale,
      height: fitted.height * baseValue * gestureScale)
    let offset = MirrorZoomMapping.contentOffset(pan: pan, drawn: drawn, pane: pane)
    withoutZoomCallbacks {
      // Scale first: shrinking the ceiling under a larger current scale is
      // the one order UIScrollView could clamp against.
      zoomScroll.zoomScale = 1
      zoomScroll.maximumZoomScale = ceiling / baseValue
      zoomScroll.minimumZoomScale = 1
      // Re-asserted here: the pinch recognizer exists once zooming is
      // possible, and the mirror must keep its raw touch stream when it runs.
      zoomScroll.pinchGestureRecognizer?.cancelsTouchesInView = false
      if let surface = liveSurface {
        surface.bounds = CGRect(
          origin: .zero,
          size: CGSize(width: fitted.width * baseValue, height: fitted.height * baseValue))
      }
      zoomScroll.zoomScale = CGFloat(gestureScale)
      // Explicit: the zoom machinery's own content size is not relied on.
      zoomScroll.contentSize = CGSize(width: drawn.width, height: drawn.height)
      zoomScroll.contentOffset = CGPoint(x: offset.x, y: offset.y)
    }
    centerZoomContent()
  }

  /// The center trick (§3.4): the content view is centred in
  /// `max(contentSize, bounds)`; `contentInset` stays zero because mutating it
  /// per sample would fight the pinch anchor.
  private func centerZoomContent() {
    guard let surface = liveSurface else { return }
    // Only write when the target differs: when the drawn picture covers the
    // pane the content view is already where UIScrollView put it, and a
    // redundant frame write per sample is main-thread work the pinch does not
    // need (§9 risk 3).
    let target = CGPoint(
      x: max(zoomScroll.contentSize.width, zoomScroll.bounds.width) / 2,
      y: max(zoomScroll.contentSize.height, zoomScroll.bounds.height) / 2)
    if surface.center != target { surface.center = target }
  }

  /// No picture: nothing to zoom or pan, but the scroll view still fills the
  /// pane so touches reach this view.
  private func layoutEmptyZoomScroll() {
    withoutZoomCallbacks {
      zoomScroll.zoomScale = 1
      zoomScroll.maximumZoomScale = 1
      zoomScroll.minimumZoomScale = 1
      zoomScroll.contentSize = zoomScroll.bounds.size
      zoomScroll.contentOffset = .zero
    }
    if let surface = liveSurface {
      surface.frame = zoomScroll.bounds
    }
    centerZoomContent()
  }

  /// A new share or a detach: the base is Fit and the gesture is gone.
  private func resetZoomScroll() {
    base = .fit
    zoomBaseline = nil
    layoutEmptyZoomScroll()
  }

  /// Put the scroll view back where the stroke found it, with callbacks
  /// suppressed so the restore never looks like a gesture (§5.7).
  private func restoreZoomBaseline() {
    guard let baseline = zoomBaseline else { return }
    withoutZoomCallbacks {
      zoomScroll.zoomScale = baseline.scale
      zoomScroll.contentOffset = baseline.offset
    }
    centerZoomContent()
  }

  /// A reconfiguration cannot keep a live native zoom: its transform belongs
  /// to the old content (§5.11).
  private func endZoomForReconfiguration() {
    guard zoomActive else { return }
    zoomScroll.pinchGestureRecognizer?.isEnabled = false
    pinchHeldDisabled = true
    zoomActive = false
  }

  /// The pinch recognizer is off for this stroke; only the last lift (or a
  /// detach) restores it.
  private func restorePinchRecognizer() {
    pinchHeldDisabled = false
    updatePinchRecognizer()
  }

  private func updatePinchRecognizer() {
    guard !pinchHeldDisabled, !zoomActive else { return }
    let enabled = pinchEnabled && session.inputMode != .touchpad
    if zoomScroll.pinchGestureRecognizer?.isEnabled != enabled {
      zoomScroll.pinchGestureRecognizer?.isEnabled = enabled
    }
  }

  /// The pinch's last lift settles the gesture scale: the low band only. The
  /// cover snap is retired because Fit/Fill is a mode, not a reading of the
  /// zoom (§6).
  private func settleGestureScale() {
    let scale = Double(zoomScroll.zoomScale)
    let settled = MirrorZoomMapping.settleGesture(scale)
    guard settled != scale else { return }
    withoutZoomCallbacks {
      zoomScroll.zoomScale = CGFloat(settled)
      // Only Fit's floor is the whole picture. At Fill, g = 1 is the cover:
      // the pan stays where the scroll view clamped it.
      if settled == MirrorGeometry.minZoom, base == .fit {
        zoomScroll.contentOffset = .zero
      }
    }
    centerZoomContent()
  }

  // MARK: - Touches

  private func point(_ touch: UITouch) -> MirrorGeometry.Point {
    let at = touch.location(in: self)
    return MirrorGeometry.Point(x: Double(at.x), y: Double(at.y))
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
    // The zoom scroll view's pinch is the mirror's only native zoom. It is
    // refused when the stroke already belongs to the Mac's scroll, when the
    // mode forbids it, and in Touchpad mode (§5.2, §5.6).
    if gestureRecognizer === zoomScroll.pinchGestureRecognizer {
      guard pinchEnabled, !trackpadActive, session.inputMode != .touchpad else { return false }
      switch strokeMode {
      case .scroll, .cancelled: return false
      case .none, .pointer, .pinch: return true
      }
    }
    guard activeTouches.count >= 2 else { return true }
    guard let owner = gestureRecognizer.view, owner !== self, !owner.isDescendant(of: self)
    else { return true }
    return false
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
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
    for touch in touches { activeTouches[touch] = touch.location(in: self) }
    if trackpadActive || canStartTrackpad {
      if trackpadBegan(time: touches.first?.timestamp ?? 0) { return }
    }
    switch activeTouches.count {
    case 1:
      if zoomActive {
        // A finger re-landing during the scroll view's zoom: it owns it.
        break
      }
      strokeMode = .pointer
      twoFinger = nil
      zoomBaseline = (zoomScroll.zoomScale, zoomScroll.contentOffset)
      if let touch = touches.first {
        beginPointer(at: point(touch))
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
      let firstFingerLocal = !mayControlStroke || panAnchor != nil
      let wasCommitted = press.isDown || strokeLease != nil
      cancelPendingTap()
      pendingStroke?.end()
      pendingStroke = nil
      releasePointer(at: nil)
      twoFingerLease?.end()
      // A pinch that began before this landing never captures a lease.
      twoFingerLease = firstFingerLocal || zoomActive
        ? nil : session.beginControlStroke(from: self, registration: callbackRegistration)
      scrollRemote = false
      strokeMode = zoomActive ? .pinch : .none // decided on the first decisive move
      if !zoomActive { zoomBaseline = (zoomScroll.zoomScale, zoomScroll.contentOffset) }
      twoFinger = MirrorTwoFingerGesture(slop: Self.touchSlop, pinchEnabled: pinchEnabled)
      rebaselineTwoFinger()
      twoFingerTap = (wasCommitted || twoFingerLease == nil) ? nil : strokeMidpoint
    default:
      cancelStroke()
    }
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
    for touch in touches { activeTouches[touch] = touch.location(in: self) }
    if trackpadActive {
      trackpadMoved(touches)
      return
    }
    // The scroll view is zooming this stroke: the mirror latches, sends
    // nothing, and touchesMoved only keeps the finger map current (§5.2, §7).
    if zoomActive { return }
    // Any move after a two-finger landing makes the secondary-click
    // candidate no longer a stationary tap.
    if activeTouches.count == 1 { twoFingerTap = nil }
    switch (activeTouches.count, strokeMode) {
    case (2, .none):
      // Classify, then apply the first step from the landing baseline so the
      // classifying move already zooms or scrolls. An ambiguous sample
      // changes nothing and waits for a decisive one.
      let pts = activeTouches.values.map { MirrorGeometry.Point(x: Double($0.x), y: Double($0.y)) }
      let spacingNow = spacing(pts)
      let midNow = midpoint(pts)
      switch classifyTwoFinger() {
      case .pinch:
        // The scroll view's pinch recognizer executes it; there is no
        // per-sample arithmetic left in the mirror.
        break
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
      // The scroll view owns the pinch; nothing per sample.
      break
    case (2, .scroll):
      let pts = activeTouches.values.map { MirrorGeometry.Point(x: Double($0.x), y: Double($0.y)) }
      sendTwoFingerScroll(from: lastMidpoint, to: midpoint(pts))
      lastSpacing = spacing(pts)
      lastMidpoint = midpoint(pts)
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
    let lifted = touches.first.map { point($0) }
    for touch in touches { activeTouches.removeValue(forKey: touch) }
    if trackpadActive {
      trackpadEnded(lifted: lifted, time: touches.first?.timestamp ?? 0)
      return
    }
    liftTransition(lifted: lifted)
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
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
    pendingStroke?.end()
    pendingStroke = nil
    twoFingerLease?.end()
    twoFingerLease = nil
    scrollRemote = false
    releasePointer(at: nil)
    for touch in touches { activeTouches.removeValue(forKey: touch) }
    if activeTouches.isEmpty {
      endStroke()
    } else {
      strokeMode = .cancelled
    }
  }

  private func rebaselineTwoFinger() {
    let pts = activeTouches.values.map { MirrorGeometry.Point(x: Double($0.x), y: Double($0.y)) }
    strokeMidpoint = midpoint(pts)
    lastSpacing = spacing(pts)
    lastMidpoint = strokeMidpoint
    twoFinger?.rebaseline(spacing: lastSpacing, mid: strokeMidpoint)
  }

  private func classifyTwoFinger() -> StrokeMode {
    let pts = activeTouches.values.map { MirrorGeometry.Point(x: Double($0.x), y: Double($0.y)) }
    let spacingNow = spacing(pts)
    let midNow = midpoint(pts)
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
    if strokeMode == .scroll, let picture {
      // A scroll sends only when its landing midpoint started on the
      // frame. A later re-baseline does not change this.
      let fraction = frameFraction(at: strokeMidpoint, picture: picture)
      scrollInFrame = fraction.map(MirrorGeometry.isInsideFrame) ?? false
    } else if strokeMode == .scroll {
      scrollInFrame = false
    }
    return strokeMode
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
        } else {
          // A tap is down + up after lift, sent together or not at all.
          sendTap()
        }
      } else if strokeMode == .none, let tap = twoFingerTap {
        // A two-finger tap that neither pinched nor scrolled is the explicit
        // secondary click.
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
    twoFingerTap = nil
    pendingStroke?.end()
    pendingStroke = nil
    twoFingerLease?.end()
    twoFingerLease = nil
    scrollRemote = false
    if zoomActive {
      // A third finger: switch off the native zoom, put the scroll view back
      // where the stroke found it, and keep the pinch off until every finger
      // lifts (§5.7).
      zoomScroll.pinchGestureRecognizer?.isEnabled = false
      pinchHeldDisabled = true
      zoomActive = false
    }
    restoreZoomBaseline()
    gesture = "idle"
    strokeMode = .cancelled
    twoFinger = nil
    scrollInFrame = false
    cancelHoldTimer()
    cancelTrailingDelivery()
    sendViewportChange()
    if activeTouches.isEmpty { restorePinchRecognizer() }
  }

  /// Drop everything that belonged to a drawing or lease that is gone. Never
  /// sends a click: a committed press is balanced once, and fingers still
  /// down stay latched out until they lift.
  private func discardGesture(balancePress: Bool) {
    cancelHoldTimer()
    cancelTrailingDelivery()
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
    if zoomActive {
      zoomScroll.pinchGestureRecognizer?.isEnabled = false
      pinchHeldDisabled = true
      zoomActive = false
    }
    zoomBaseline = nil
    if activeTouches.isEmpty { restorePinchRecognizer() }
    if !activeTouches.isEmpty { strokeMode = .cancelled }
  }

  private func endStroke() {
    let mode = strokeMode
    strokeMode = .none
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
    restorePinchRecognizer()
    zoomBaseline = nil
    if gesture != "idle" {
      gesture = "idle"
      sendViewportChange()
    }
  }

  private func spacing(_ pts: [MirrorGeometry.Point]) -> Double {
    guard pts.count == 2 else { return 0 }
    return hypot(pts[1].x - pts[0].x, pts[1].y - pts[0].y)
  }

  private func midpoint(_ pts: [MirrorGeometry.Point]) -> MirrorGeometry.Point {
    guard pts.count == 2 else { return .zero }
    return MirrorGeometry.Point(x: (pts[0].x + pts[1].x) / 2, y: (pts[0].y + pts[1].y) / 2)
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

  private func beginPointer(at point: MirrorGeometry.Point) {
    releasePointer(at: nil)
    pendingStroke?.end()
    pendingStroke = nil
    downPoint = point
    holdFired = false
    pendingFraction = nil
    panAnchor = nil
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
    // Buffer the press: nothing travels until lift (tap), slop or hold. The
    // lease is captured now, so a later grant can never adopt this touch.
    pendingStroke = stroke
    pendingFraction = MirrorGeometry.clampToFrame(frac, picture: picture)
    holdTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
      guard let self, self.strokeMode == .pointer, !self.press.isDown else { return }
      self.holdFired = true
      self.commitPointer()
    }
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
    pendingFraction = nil
    pendingStroke = nil
    strokeLease = stroke
    stroke.send(MirrorInput.pointer(action: "leftDown", x: started.x, y: started.y))
  }

  private func movePointer(at point: MirrorGeometry.Point) {
    guard let picture else { return }
    if press.isDown {
      let raw = frameFraction(at: point, picture: picture)
      // Every move updates the cache, before the slop test: a nil conversion
      // sends nothing and keeps the cache.
      guard let frac = press.move(raw, picture: picture) else { return }
      guard hypot(point.x - downPoint.x, point.y - downPoint.y) > Self.touchSlop || holdFired else { return }
      cancelHoldTimer()
      strokeLease?.send(MirrorInput.pointer(action: "move", x: frac.x, y: frac.y))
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
    strokeLease?.send(MirrorInput.pointer(action: "move", x: moved.x, y: moved.y))
  }

  /// The release: cancel the hold, then send `leftUp` with what the press
  /// returns — the clamped point, or the cached fraction when the point is
  /// nil. The only place the press is cleared, besides the connect flush
  /// below (which uses the same cached fraction and also clears).
  private func releasePointer(at point: MirrorGeometry.Point?) {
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
    strokeLease?.send(MirrorInput.pointer(action: "leftUp", x: frac.x, y: frac.y))
    strokeLease?.end()
    strokeLease = nil
  }

  private func cancelPendingTap() {
    pendingFraction = nil
    cancelHoldTimer()
  }

  /// A stationary tap: down and up leave together at the buffered in-frame
  /// start, under the lease captured when the finger landed.
  private func sendTap() {
    cancelHoldTimer()
    guard let frac = pendingFraction, let stroke = pendingStroke else {
      pendingFraction = nil
      pendingStroke?.end()
      pendingStroke = nil
      return
    }
    pendingFraction = nil
    pendingStroke = nil
    stroke.send(MirrorInput.pointer(action: "leftDown", x: frac.x, y: frac.y))
    stroke.send(MirrorInput.pointer(action: "leftUp", x: frac.x, y: frac.y))
    stroke.end()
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
    stroke.send(MirrorInput.pointer(action: "rightDown", x: frac.x, y: frac.y))
    stroke.send(MirrorInput.pointer(action: "rightUp", x: frac.x, y: frac.y))
    stroke.end()
    twoFingerLease = nil
  }

  // MARK: - Touchpad (relative pointer over the same absolute events)

  /// The session's mode changed: no gesture crosses it, and a pressed button
  /// is balanced once. Returning to Direct Touch drops the interpreter, so a
  /// later Touchpad seeds from its first valid point.
  func inputModeChanged() {
    MainActor.assumeIsolated {
      if strokeMode != .none && strokeMode != .cancelled { cancelStroke() }
      discardTrackpad()
      if session.inputMode == .directTouch { trackpad = MirrorTrackpadInterpreter() }
      // Touchpad mode takes the pinch recognizer away from the zoom view
      // (§5.6).
      updatePinchRecognizer()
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
    sendTrackpad(trackpad.cancel())
    trackpadLease = nil
    trackpadActive = false
    if !activeTouches.isEmpty && strokeMode != .cancelled { strokeMode = .cancelled }
  }

  private func sendTrackpad(_ events: [MirrorTrackpadEvent]) {
    guard let lease = trackpadLease else { return }
    for event in events {
      switch event {
      case let .pointer(action, fraction):
        lease.send(MirrorInput.pointer(action: action, x: fraction.x, y: fraction.y))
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

  /// Local pan, clamped to this device's drawing. Never a Mac message. The
  /// pan model is the scroll view's offset re-read, so it is written back
  /// through the same mapping.
  private func panBy(_ delta: MirrorGeometry.Point) {
    guard let picture, MirrorGeometry.isDrawable(pane: pane, picture: picture) else { return }
    let drawing = pictureDrawing(picture)
    let fitted = MirrorGeometry.fittedSize(pane: pane, picture: picture)
    let target = MirrorGeometry.clampPan(
      MirrorGeometry.Point(x: drawing.pan.x + delta.x, y: drawing.pan.y + delta.y),
      limits: MirrorGeometry.panLimits(pane: pane, fitted: fitted, zoom: drawing.zoom))
    let drawn = MirrorGeometry.Size(
      width: fitted.width * drawing.zoom, height: fitted.height * drawing.zoom)
    let offset = MirrorZoomMapping.contentOffset(pan: target, drawn: drawn, pane: pane)
    withoutZoomCallbacks {
      zoomScroll.contentOffset = CGPoint(x: offset.x, y: offset.y)
    }
    sendViewportChangeThrottled()
  }

  /// Synchronously takes the held pointer's release, if any, as a wire
  /// payload. `connect` captures this together with the epoch bump, before
  /// any suspension, so an overlapping replacement cannot miss it. The press
  /// clears here; the matching release moment is the only other place.
  func capturePointerRelease() -> Data? {
    cancelHoldTimer()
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
    guard !session.controlInputArmed else { return }
    mayControlStroke = false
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
    hideKeyboard()
  }

  /// Called by the session when input is revoked or the view is retired.
  func clearControlInput() {
    mayControlStroke = false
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
    hideKeyboard()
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
      let bridge = MirrorKeyboardBridge(host: self) { [weak self] events in
        self?.sendKeyboard(events, generation: generation)
      }
      bridge.onResign = { [weak self] in self?.keyboardResigned(generation: generation) }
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
  /// lease, generation and wire event a hardware key uses. False when no
  /// stroke may start now or the usage is outside the key row's fixed set. It
  /// changes no keyboard state and never asks the Mac for control.
  func tapHIDKey(_ hidUsage: UInt32) -> Bool {
    guard MirrorHID.rowUsages.contains(hidUsage) else { return false }
    guard let stroke = session.beginKeyboardStroke(from: self, registration: callbackRegistration)
    else { return false }
    stroke.send(.key(hidUsage: hidUsage, down: true, modifiers: 0))
    stroke.send(.key(hidUsage: hidUsage, down: false, modifiers: 0))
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
  /// lease captured when the keyboard was shown.
  private func sendKeyboard(_ events: [MirrorInput], generation: UInt64) {
    guard generation == keyboardGeneration, let stroke = keyboardStroke, !events.isEmpty
    else { return }
    for event in events { stroke.send(event) }
  }

  private func cancelHoldTimer() {
    holdTimer?.invalidate()
    holdTimer = nil
  }
}

// MARK: - The pinch's delegate

extension AppShareMirrorView {
  func viewForZooming(in scrollView: UIScrollView) -> UIView? {
    guard let picture, MirrorGeometry.isDrawable(pane: pane, picture: picture) else { return nil }
    return liveSurface
  }

  func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
    guard !suppressZoomCallbacks else { return }
    let wanted: Bool = {
      switch strokeMode {
      case .scroll, .cancelled: return false
      case .none, .pointer, .pinch: return true
      }
    }()
    let drawable = picture.map { MirrorGeometry.isDrawable(pane: pane, picture: $0) } ?? false
    guard wanted, drawable, pinchEnabled, !trackpadActive, session.inputMode != .touchpad else {
      // The stroke is not the pinch's: switch it off until every finger lifts.
      scrollView.pinchGestureRecognizer?.isEnabled = false
      pinchHeldDisabled = true
      return
    }
    zoomActive = true
    twoFingerTap = nil
    twoFingerLease?.end()
    twoFingerLease = nil
    if zoomBaseline == nil {
      zoomBaseline = (scrollView.zoomScale, scrollView.contentOffset)
    }
    gesture = "pinching"
    sendViewportChange()
  }

  func scrollViewDidZoom(_ scrollView: UIScrollView) {
    guard !suppressZoomCallbacks else { return }
    // The scroll view already applied the transform; this only keeps the
    // centering and the 30 Hz JS event in step.
    centerZoomContent()
    sendViewportChangeThrottled()
  }

  func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
    guard !suppressZoomCallbacks else { return }
    // A pinch the mirror refused (the Mac's scroll was decided first, or the
    // mode forbids it) must not settle or latch that stroke.
    let wasOurs = zoomActive
    zoomActive = false
    guard wasOurs else { return }
    settleGestureScale()
    gesture = "idle"
    flushTrailingDelivery()
    sendViewportChange()
    if activeTouches.isEmpty {
      restorePinchRecognizer()
    } else {
      // The pinch is over but fingers remain: ignore them until every one
      // lifts, exactly like a stroke that stays classified (§7).
      strokeMode = .cancelled
      twoFinger = nil
      twoFingerLease?.end()
      twoFingerLease = nil
    }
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
