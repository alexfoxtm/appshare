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

  private lazy var pictureLayer: CALayer = {
    let pictureLayer = CALayer()
    pictureLayer.contentsGravity = .resize
    layer.masksToBounds = true
    layer.addSublayer(pictureLayer)
    return pictureLayer
  }()

  override class var layerClass: AnyClass { CALayer.self }

  func applyPictureRect(_ rect: MirrorGeometry.Rect) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    pictureLayer.frame = CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
    CATransaction.commit()
  }

  private func setPictureContents(_ image: Any?) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    pictureLayer.contents = image
    CATransaction.commit()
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
      removeFromSuperview()
      return
    }
    view.prepareLiveHost(self, session: session)
    // The drawing surface never receives touches: the mirror view above it
    // owns the gesture, including multiple contacts.
    isUserInteractionEnabled = false
    if superview !== view {
      frame = view.bounds
      autoresizingMask = [.flexibleWidth, .flexibleHeight]
      view.insertSubview(self, at: 0)
    }
    view.syncLivePictureGeometry()
    reevaluateReady()
  }

  func isIntendedHost(_ view: AppShareMirrorView) -> Bool {
    intendedHost === view
  }

  func attach(tag: MirrorPictureGrantTag, nonce: UInt64, onAck: @escaping @MainActor (MirrorRenderDriver.Ack) -> Bool) {
    guard driver.bind(tag: tag, nonce: nonce) else { return }
    liveAck = onAck
    setPictureContents(nil)
  }

  @discardableResult
  func revoke(expectedTag: MirrorPictureGrantTag, expectedNonce: UInt64) -> Bool {
    guard driver.revoke(expectedTag: expectedTag, expectedNonce: expectedNonce) else { return false }
    liveAck = nil
    setPictureContents(nil)
    return true
  }

  nonisolated func renderOffer(pixel: MirrorHEVCDecodedPixel, tag: MirrorPictureGrantTag, nonce: UInt64) {
    let image = CIImage(cvPixelBuffer: pixel.buffer)
    let cg = Self.context.createCGImage(image, from: image.extent)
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
      setPictureContents(commit.image)
      driver.confirmCommit(commit)
      reevaluateReady()
    }) {
      scheduleDrain()
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    reevaluateReady()
  }

  override func didMoveToSuperview() {
    super.didMoveToSuperview()
    reevaluateReady()
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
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
    reevaluateReady()
  }

  @objc private func presentationChanged(_ note: Notification) {
    guard let window, let host = intendedHost, let session, session.liveViewHost === host,
          superview === host, host.window === window,
          (note.object as? UIWindow) === window ||
            (window.windowScene != nil && (note.object as? UIScene) === window.windowScene)
    else { return }
    if note.name == UIWindow.didResignKeyNotification || note.name == UIScene.willDeactivateNotification {
      session.controlViewDetached(session.viewCallbackOwner)
    } else {
      reevaluateReady()
    }
  }

  func canAcceptControl(for host: AppShareMirrorView) -> Bool {
    guard intendedHost === host, superview === host, let window,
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
    if let host = intendedHost, let session, session.liveViewHost === host,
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
