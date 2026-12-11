import CoreImage
import CoreVideo
import UIKit

/// Assigns picture contents on main. The current host can consume the latest
/// confirmed assignment synchronously once its window and layout are eligible.
final class MirrorPictureSurface: UIView {
  private nonisolated let driver = MirrorRenderDriver()
  private nonisolated static let context = CIContext(options: [.cacheIntermediates: false])
  private weak var intendedHost: AppShareMirrorView?
  private var liveAck: (@MainActor (MirrorRenderDriver.Ack) -> Bool)?

  override class var layerClass: AnyClass { CALayer.self }

  func host(in view: AppShareMirrorView?, session: MirrorSession) {
    let previous = intendedHost
    intendedHost = view
    session.liveViewHost = view
    if previous !== view { previous?.detach() }
    guard let view else {
      removeFromSuperview()
      return
    }
    view.prepareLiveHost(self, session: session)
    if superview !== view {
      frame = view.bounds
      autoresizingMask = [.flexibleWidth, .flexibleHeight]
      view.insertSubview(self, at: 0)
    }
    reevaluateReady()
  }

  func isIntendedHost(_ view: AppShareMirrorView) -> Bool {
    intendedHost === view
  }

  func attach(tag: MirrorPictureGrantTag, nonce: UInt64, onAck: @escaping @MainActor (MirrorRenderDriver.Ack) -> Bool) {
    guard driver.bind(tag: tag, nonce: nonce) else { return }
    liveAck = onAck
    layer.contents = nil
  }

  @discardableResult
  func revoke(expectedTag: MirrorPictureGrantTag, expectedNonce: UInt64) -> Bool {
    guard driver.revoke(expectedTag: expectedTag, expectedNonce: expectedNonce) else { return false }
    liveAck = nil
    layer.contents = nil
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
      guard driver.checkCommit(commit) else { return }
      layer.contents = commit.image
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
    reevaluateReady()
  }

  func reevaluateReady() {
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
