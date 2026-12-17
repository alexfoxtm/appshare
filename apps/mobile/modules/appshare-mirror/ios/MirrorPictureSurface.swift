import CoreImage
import CoreVideo
import UIKit

/// Assigns picture contents on main. The current host can consume the latest
/// confirmed assignment synchronously once its window and layout are eligible.
final class MirrorPictureSurface: UIView {
  private nonisolated let driver = MirrorRenderDriver()
  private nonisolated static let context = CIContext(options: [.cacheIntermediates: false])
  private weak var session: MirrorSession?
  private weak var intendedHost: AppShareMirrorView?
  private var liveAck: (@MainActor (MirrorRenderDriver.Ack) -> Bool)?
  /// Bounded screenshot/foreground-loss state. A short loss keeps the grant
  /// while frames may stall waiting for a keyframe; resume re-asks with the
  /// exact owner/grant revalidation as any other path.
  private var suspension = MirrorPictureSuspension()
  /// The one expiry of the current loss, armed when it starts and cancelled by
  /// any resume, attach, revoke or unhost. It captures the exact owner/grant,
  /// so a timer that outlives a replacement can never close the replacement.
  private var expiryTask: Task<Void, Never>?
  /// Identifies the armed expiry: a task that wakes after a cancel and a new
  /// loss can never act as a second timer for it.
  private var expiryGeneration: UInt64 = 0
  /// The one held frame of a replaced picture: the last drawn image stays on
  /// the layer, dimmed and never interactive, until the next picture draws or
  /// the opening's own deadline passes. One frame, no file, no animation.
  private var openingHold = MirrorOpeningHold()
  private var openingHoldTask: Task<Void, Never>?
  /// Dim enough that an old picture cannot read as live, light enough to keep
  /// the picture's shape while the next display opens.
  private static let openingHoldOpacity: Float = 0.45

  /// The Mac's picture, and the opaque cover the app-switcher snapshot must
  /// see instead while the app is not active (see `MirrorSnapshotCover`).
  private let pictureLayer = CALayer()
  /// The same image as `pictureLayer.contents`, kept typed for Select text.
  private var pictureImage: CGImage?
  private let snapshotCover = MirrorSnapshotCover(frame: .zero)
  /// The Select text still: above the picture, below the app-switcher cover.
  private let textSelection = MirrorTextSelectionView(frame: .zero)
  /// The still ended for any reason, including this surface's own drops: the
  /// host hears it here so its chrome never outlives it.
  var onTextSelectionEnd: (() -> Void)?

  override class var layerClass: AnyClass { CALayer.self }

  override init(frame: CGRect) {
    super.init(frame: frame)
    layer.masksToBounds = true
    pictureLayer.contentsGravity = .resize
    // The picture first: the cover is a subview, so its layer draws above it.
    layer.addSublayer(pictureLayer)
    addSubview(snapshotCover)
    textSelection.onEnd = { [weak self] reason in self?.endTextSelection(reason) }
    insertSubview(textSelection, belowSubview: snapshotCover)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  /// Places the picture. Fill rects (`covering`) are held to this surface's
  /// own bounds: whatever pane the host computed them for, the drawing area
  /// never shows a band at the right or bottom. Fit rects stay as given.
  func applyPictureRect(_ rect: MirrorGeometry.Rect, covering: Bool = false) {
    let placed = covering
      ? MirrorGeometry.coveringRect(
        rect, in: MirrorGeometry.Size(width: Double(bounds.width), height: Double(bounds.height)))
      : rect
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    pictureLayer.frame = CGRect(
      x: placed.x, y: placed.y, width: placed.width, height: placed.height)
    CATransaction.commit()
  }

  private func setPictureContents(_ image: AnyObject?) {
    // The driver hands contents back untyped: keep the typed image only when
    // it really is one, never by force.
    pictureImage = image.flatMap { contents in
      guard CFGetTypeID(contents) == CGImage.typeID else { return nil }
      return (contents as! CGImage)
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    pictureLayer.contents = image
    CATransaction.commit()
  }

  /// A grant replaced on the same live connection keeps its last drawn frame,
  /// dimmed, until the next picture draws or the opening's own deadline
  /// passes. A first start, another Mac, a background surface or no deadline
  /// clears as before.
  private func beginOpeningHold(previous: MirrorPictureGrantTag?, next: MirrorPictureGrantTag) {
    endOpeningHold(clearsPicture: false)
    guard MirrorOpeningHold.admits(
      previousOwner: previous?.owner, nextOwner: next.owner,
      hasPicture: pictureLayer.contents != nil,
      appActive: UIApplication.shared.applicationState == .active,
      hosted: superview != nil && window != nil),
      let remaining = session?.pictureOpeningRemaining,
      openingHold.begin(deadline: remaining)
    else {
      setPictureContents(nil)
      return
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    pictureLayer.opacity = Self.openingHoldOpacity
    CATransaction.commit()
    armOpeningHoldExpiry(remaining)
  }

  /// The one hold's one deadline, from the opening request itself: never a
  /// new bound invented here.
  private func armOpeningHoldExpiry(_ remaining: TimeInterval) {
    openingHoldTask?.cancel()
    openingHoldTask = Task { @MainActor [weak self] in
      do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
      guard let self, self.openingHold.isHolding else { return }
      self.endOpeningHold(clearsPicture: true)
    }
  }

  /// Ends the hold if one is active. A late end can never touch a live picture:
  /// only the hold it started restores opacity, and only a failed opening
  /// clears the frame it kept.
  private func endOpeningHold(clearsPicture: Bool) {
    openingHoldTask?.cancel()
    openingHoldTask = nil
    guard openingHold.release() == .release else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    pictureLayer.opacity = 1
    if clearsPicture { pictureLayer.contents = nil }
    CATransaction.commit()
  }

  /// The held frame is replaced in the same turn: the new image and full
  /// opacity land together, so there is no blank between them.
  private func presentCommit(_ image: AnyObject) {
    let wasHolding = openingHold.isHolding
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    pictureLayer.contents = image
    if wasHolding { pictureLayer.opacity = 1 }
    CATransaction.commit()
    guard wasHolding else { return }
    openingHoldTask?.cancel()
    openingHoldTask = nil
    _ = openingHold.drawn()
  }

  func host(in view: AppShareMirrorView?, session: MirrorSession) {
    self.session = session
    let previous = intendedHost
    intendedHost = view
    session.liveViewHost = view
    if previous !== view {
      previous?.detach()
      // The cached assignment was confirmed in the old host. Moving the
      // surface is not a new presentation: require a fresh commit before
      // any acknowledgement, so a stale rehost can never arm input.
      driver.discardReadyCandidate()
    }
    guard let view else {
      // Unhosted: no presentation can resume a held loss, so its expiry must
      // not end a share this surface no longer shows.
      endTextSelection(.left)
      clearSuspension()
      endOpeningHold(clearsPicture: true)
      removeFromSuperview()
      return
    }
    view.prepareLiveHost(self, session: session)
    // The drawing surface never receives touches: the mirror view above it
    // owns the gesture, including multiple contacts. While Select text shows,
    // its still takes them instead.
    if !textSelection.isShowing { isUserInteractionEnabled = false }
    if superview !== view {
      autoresizingMask = [.flexibleWidth, .flexibleHeight]
      view.insertSubview(self, at: 0)
    }
    // Frame it explicitly, every host: a surface left at an old size would
    // centre the picture in that old size and leave bands at the right and
    // bottom however far Fill zooms.
    frame = view.bounds
    view.syncLivePictureGeometry()
    reevaluateReady()
  }

  func isIntendedHost(_ view: AppShareMirrorView) -> Bool {
    intendedHost === view
  }

  func attach(tag: MirrorPictureGrantTag, nonce: UInt64, onAck: @escaping @MainActor (MirrorRenderDriver.Ack) -> Bool) {
    let previous = driver.activeGrant
    guard driver.bind(tag: tag, nonce: nonce) else { return }
    clearSuspension()
    liveAck = onAck
    beginOpeningHold(previous: previous, next: tag)
  }

  @discardableResult
  func revoke(expectedTag: MirrorPictureGrantTag, expectedNonce: UInt64) -> Bool {
    guard driver.revoke(expectedTag: expectedTag, expectedNonce: expectedNonce) else { return false }
    clearSuspension()
    liveAck = nil
    endOpeningHold(clearsPicture: false)
    setPictureContents(nil)
    return true
  }

  /// Whether Select text holds a still over the picture.
  var isSelectingText: Bool { textSelection.isShowing }

  /// Freezes the picture now drawn for Select text. The still sits over the
  /// live picture and under the app-switcher cover; this surface takes the
  /// touches while it is up, so none of them reach the Mac.
  @discardableResult
  func beginTextSelection() -> Bool {
    guard !textSelection.isShowing, MirrorTextSelectionView.isSupported,
      let image = pictureImage, window != nil,
      window?.windowScene?.activationState == .foregroundActive,
      UIApplication.shared.applicationState == .active
    else { return false }
    textSelection.frame = bounds
    guard textSelection.show(image: image, pictureFrame: pictureLayer.frame) else { return false }
    isUserInteractionEnabled = true
    return true
  }

  /// Ends the still at once: every reason is final, so the frame is cleared
  /// here and never kept for a later resume.
  func endTextSelection(_ reason: MirrorTextSelectionEnd) {
    guard textSelection.isShowing else { return }
    textSelection.handle(reason)
    isUserInteractionEnabled = false
    onTextSelectionEnd?()
  }

  nonisolated func renderOffer(pixel: MirrorHEVCDecodedPixel, tag: MirrorPictureGrantTag, nonce: UInt64) {
    let image = CIImage(cvPixelBuffer: pixel.buffer)
    // Only the visible picture is drawn: the buffer is block-aligned, and its
    // padding band would otherwise sit under the picture's bottom and right
    // edges (see MirrorGeometry.cleanPicture). Core Image's origin is the
    // picture's bottom-left, so the top-left crop is flipped into it.
    let coded = MirrorGeometry.Size(
      width: Double(CVPixelBufferGetWidth(pixel.buffer)),
      height: Double(CVPixelBufferGetHeight(pixel.buffer)))
    let visible = MirrorGeometry.imageRect(pixel.crop, in: coded)
    let crop = CGRect(
      x: visible.x, y: visible.y, width: visible.width, height: visible.height)
    let cg = Self.context.createCGImage(image.cropped(to: crop), from: crop)
    guard driver.offer(tag: tag, nonce: nonce, sequence: pixel.sequence, size: pixel.size, image: cg),
      driver.claimDrain()
    else { return }
    scheduleDrain()
  }

  private nonisolated func scheduleDrain() {
    DispatchQueue.main.async { [weak self] in self?.drainCommits() }
  }

  private func drainCommits() {
    if driver.drainTurn({ commit in
      guard session?.isCurrent(owner: commit.grant.owner) == true, driver.checkCommit(commit) else { return }
      if commit.grant.windowId != nil, session?.pictureGrant(owner: commit.grant.owner) != commit.grant {
        return
      }
      presentCommit(commit.image)
      driver.confirmCommit(commit)
      reevaluateReady()
    }) {
      scheduleDrain()
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    snapshotCover.frame = bounds
    textSelection.frame = bounds
    // Autoresizing just changed this surface's bounds: re-derive the picture
    // rect from the host's pane now, so the layer is never one layout behind.
    intendedHost?.syncLivePictureGeometry()
    // A still follows the picture's place and size through a rotation or an
    // iPad resize; its pixels stay the frozen ones.
    if textSelection.isShowing { textSelection.place(pictureFrame: pictureLayer.frame) }
    reevaluateReady()
  }

  override func didMoveToSuperview() {
    super.didMoveToSuperview()
    reevaluateReady()
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    // A surface out of every window has no presentation to resume: its loss
    // and expiry die with the presentation. A held frame is not kept for a
    // window nobody can see.
    if window == nil {
      endTextSelection(.left)
      clearSuspension()
      endOpeningHold(clearsPicture: true)
    }
    if let window { snapshotCover.rehosted(sceneState: window.windowScene?.activationState) }
    let center = NotificationCenter.default
    for name in [UIWindow.didResignKeyNotification, UIWindow.didBecomeKeyNotification,
                 UIScene.willDeactivateNotification, UIScene.didActivateNotification] {
      center.removeObserver(self, name: name, object: nil)
      guard let window else { continue }
      let isScene = name == UIScene.willDeactivateNotification || name == UIScene.didActivateNotification
      let observed: AnyObject? = isScene ? window.windowScene : window
      if let observed {
        center.addObserver(self, selector: #selector(presentationChanged(_:)), name: name, object: observed)
      }
    }
    // App-wide: a screenshot keeps the app active, so the window/scene pair
    // above never fires for it. Resume runs here too, on returning to active
    // and right after the screenshot notification.
    center.removeObserver(self, name: UIApplication.didBecomeActiveNotification, object: nil)
    center.addObserver(
      self, selector: #selector(appBecameActive), name: UIApplication.didBecomeActiveNotification,
      object: nil)
    // App-wide: the app-switcher snapshot is taken between willResignActive
    // and didEnterBackground, before any React render, so the opaque cover
    // must be up synchronously here.
    center.removeObserver(self, name: UIApplication.willResignActiveNotification, object: nil)
    center.addObserver(
      self, selector: #selector(appResignedActive),
      name: UIApplication.willResignActiveNotification, object: nil)
    center.removeObserver(self, name: UIApplication.userDidTakeScreenshotNotification, object: nil)
    center.addObserver(
      self, selector: #selector(screenshotTaken), name: UIApplication.userDidTakeScreenshotNotification,
      object: nil)
    reevaluateReady()
  }

  @objc private func presentationChanged(_ note: Notification) {
    guard let window, let host = intendedHost, let session, session.liveViewHost === host,
          superview === host, host.window === window,
          (note.object as? UIWindow) === window ||
            (window.windowScene != nil && (note.object as? UIScene) === window.windowScene)
    else { return }
    if note.name == UIWindow.didResignKeyNotification || note.name == UIScene.willDeactivateNotification {
      // The app leaves the front: a held frame is never kept for a later
      // return, where it could pass for the new picture.
      endOpeningHold(clearsPicture: true)
      // A scene covers with itself: its snapshot can come before the app-wide
      // resignation finishes.
      if note.name == UIScene.willDeactivateNotification { snapshotCover.cover() }
      // The still is a frame of a screen that may be gone or covered: it ends
      // with the presentation, before any snapshot.
      endTextSelection(.backgrounded)
      suspendPicture()
    } else {
      resumePicture()
      if note.name == UIScene.didActivateNotification { uncoverIfActive() }
    }
  }

  /// Drops the loss and its armed expiry together: a cleared suspension can
  /// never leave a timer that still closes the picture.
  private func clearSuspension() {
    expiryTask?.cancel()
    expiryTask = nil
    suspension.clear()
  }

  /// A short loss keeps the grant and the control lease: mark it suspended,
  /// pause input, and arm its one expiry now. Frames may stall waiting for a
  /// keyframe; resume re-asks for one. A repeat never extends the bound.
  private func suspendPicture() {
    guard let session, let host = intendedHost, session.liveViewHost === host else { return }
    let now = MirrorPictureSuspension.now
    guard suspension.suspend(now: now) else { return }
    let owner = session.ownerEpoch
    let grant = driver.activeGrant
    // Keep the controlled share: the lease and its revision stay, input is
    // balanced by the view's normal controlChanged path, and only the exact
    // owner may bring it back.
    session.pauseControlForPictureLoss(owner: owner)
    armExpiry(session: session, owner: owner, grant: grant, remaining: suspension.remaining(now: now))
  }

  /// The bound is a deadline, not something a later event discovers: the one
  /// timer is armed when the loss starts. It captures the owner and grant of
  /// that moment, so firing after a replacement is a no-op instead of a close.
  private func armExpiry(
    session: MirrorSession, owner: Int, grant: MirrorPictureGrantTag?, remaining: TimeInterval
  ) {
    expiryTask?.cancel()
    expiryGeneration &+= 1
    let generation = expiryGeneration
    expiryTask = Task { @MainActor [weak self, weak session] in
      var left = remaining
      while true {
        do { try await Task.sleep(for: .seconds(left)) } catch { return }
        // One unwrap per wake: the strong references live for this turn only,
        // never across the sleep that follows.
        guard let self, let session, self.expiryGeneration == generation else { return }
        if self.suspension.expire(now: MirrorPictureSuspension.now) {
          self.expiryFired(session: session, owner: owner, grant: grant)
          return
        }
        // The sleep clock can reach the deadline before the monotonic one
        // (a frozen process). Wait out the same deadline, never a new one.
        guard self.suspension.isSuspended else { return }
        left = self.suspension.remaining(now: MirrorPictureSuspension.now)
      }
    }
  }

  /// The armed deadline fired once. The loss is already ended, so only the
  /// exact picture it began under may be closed: the close revalidates the
  /// owner and grant again, and a replacement owns its own share.
  private func expiryFired(session: MirrorSession, owner: Int, grant: MirrorPictureGrantTag?) {
    expiryTask = nil
    guard session.isCurrent(owner: owner), session.pictureGrant(owner: owner) == grant else {
      // A replacement is not this loss's to end or to leave paused.
      suspension.clear()
      session.endControlPictureLoss()
      return
    }
    // Keep the pause until the close retires control: dropping it here would
    // hand input back for the turn between this and the closed picture.
    Task { @MainActor [weak session] in
      await session?.endAfterPictureSuspension(expectedOwner: owner, grant: grant)
    }
  }

  /// Resume without a reconnect: revalidate the exact owner/grant the same
  /// way the attach/ack paths do, bring control back only for that exact
  /// lease, re-run the existing readiness resume, then ask for one keyframe so
  /// a stalled decoder redraws. An expired bound or a replaced grant never
  /// resumes.
  private func resumePicture() {
    guard let session, let host = intendedHost, session.liveViewHost === host,
          superview === host, let window, host.window === window
    else { return }
    guard suspension.isSuspended else {
      // An ended loss is terminal: it waits for a new attach, never a resume.
      if suspension.isEnded { return }
      reevaluateReady()
      return
    }
    guard window.isKeyWindow,
          window.windowScene?.activationState == .foregroundActive,
          UIApplication.shared.applicationState == .active
    else { return }
    switch suspension.resume(now: MirrorPictureSuspension.now) {
    case .expired:
      // The bound passed. End the exact picture here too, in case this
      // resume observed the deadline before the armed timer did; a resume
      // must never re-arm input against a grant the loss outlived.
      expiryTask?.cancel()
      expiryTask = nil
      guard let grant = driver.activeGrant,
            session.isCurrent(owner: grant.owner),
            session.pictureGrant(owner: grant.owner) == grant
      else {
        session.endControlPictureLoss()
        return
      }
      // The pause stays until the close retires control: dropping it first
      // would hand input back for the turn before the picture closes. The
      // close checks this exact owner and grant again after the hop.
      Task { @MainActor [weak session] in
        await session?.endAfterPictureSuspension(expectedOwner: grant.owner, grant: grant)
      }
      return
    case .resumed:
      break
    }
    expiryTask?.cancel()
    expiryTask = nil
    guard let grant = driver.activeGrant,
          session.isCurrent(owner: grant.owner),
          session.pictureGrant(owner: grant.owner) == grant
    else {
      // Nothing usable came back: control stays paused rather than arming
      // against a picture that is no longer presented.
      session.endControlPictureLoss()
      reevaluateReady()
      return
    }
    // The suspension is consumed either way. Control may refuse to come back
    // (lease, presentation or scene changed), but a decoder left waiting for
    // a keyframe would never redraw, so the one keyframe ask is not tied to
    // the control outcome.
    if !session.resumeControlAfterPictureLoss(owner: grant.owner, grant: grant) {
      session.endControlPictureLoss()
    }
    reevaluateReady()
    session.requestKeyframe(origin: grant)
  }

  @objc private func appBecameActive() {
    resumePicture()
    uncoverIfActive()
  }

  /// Synchronous, so the app-switcher snapshot is the cover, not the Mac.
  /// The cover goes up first, then the held frame ends: a return must never
  /// uncover a frame that could pass for the new picture.
  @objc private func appResignedActive() {
    // The still goes in the same turn, under the cover the snapshot sees.
    endTextSelection(.backgrounded)
    snapshotCover.cover()
    endOpeningHold(clearsPicture: true)
  }

  /// Uncover only when this surface's scene is active: another scene's
  /// activation must not uncover this one.
  private func uncoverIfActive() {
    snapshotCover.uncover(sceneState: window?.windowScene?.activationState)
  }

  @objc private func screenshotTaken() {
    // The capture is already taken and the app is still active: mark the
    // loss, then immediately run the same resume so the stream continues
    // with no reconnect.
    suspendPicture()
    resumePicture()
  }

  func canAcceptControl(for host: AppShareMirrorView) -> Bool {
    // A held frame is the old picture, never a live one: it can never arm
    // input, exactly like the blank it replaced.
    guard !openingHold.isHolding,
      intendedHost === host, superview === host, let window,
          host.window === window, window.isKeyWindow,
          window.windowScene?.activationState == .foregroundActive,
          bounds.width > 0, bounds.height > 0, host.bounds.width > 0, host.bounds.height > 0,
          pictureLayer.contents != nil, window.bounds.intersects(convert(bounds, to: window))
    else { return false }
    var next: UIView? = self
    while let view = next {
      guard !view.isHidden, view.alpha > 0.01 else { return false }
      if view === window { return true }
      next = view.superview
    }
    return false
  }

  func reevaluateReady() {
    // While a bounded loss holds the exact picture, a layout pass must not
    // turn it into a detach: that would close the controlled share the loss
    // is supposed to survive. The suspension's own resume decides.
    if let host = intendedHost, let session, session.liveViewHost === host,
       !suspension.isSuspended,
       !canAcceptControl(for: host), session.canPresentControl != nil {
      session.controlViewDetached(session.viewCallbackOwner, layoutCheck: true)
    }
    guard let intendedHost, superview === intendedHost, let window,
      intendedHost.window === window, let liveAck,
      bounds.width > 0, bounds.height > 0,
      intendedHost.bounds.width > 0, intendedHost.bounds.height > 0
    else { return }

    var ancestor: UIView? = self
    while let view = ancestor {
      guard !view.isHidden, view.alpha > 0.01 else { return }
      if view === window { break }
      ancestor = view.superview
    }
    guard ancestor === window, let ack = driver.takeReadyCandidate() else { return }
    let eligible = MirrorLayerEligibility(
      hosted: true, visible: true, width: Double(bounds.width), height: Double(bounds.height),
      pixelWidth: ack.size.width, pixelHeight: ack.size.height)
    guard eligible.allowsReady else { return }
    if !liveAck(ack) {
      // A pending switch can temporarily withhold this grant. A refusal
      // reevaluates the same assignment if the running grant is restored.
      driver.deferReadyCandidate(ack)
    }
  }
}
