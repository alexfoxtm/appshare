import CoreImage
import CoreVideo
import UIKit

/// The real native picture renderer for the Apple mirror (W3).
///
/// Owns one `CALayer` contents image derived from the accepted owned pixel.
/// One latest bounded UI slot (`MirrorRenderDriver`): only the latest
/// accepted image is retained and at most one main drain is scheduled, so a
/// blocked main thread accumulates no image or pixel backlog. Lifecycle and
/// callback ownership is tied to the captured `PictureGrant` and the actual
/// owning surface token (`surfaceToken`): no old picture is accepted after
/// revoke or replacement.
///
/// Threading: `renderOffer` runs on the ingress/decoder callback queue
/// (never the main actor, never under a session lock). Pixel-to-image
/// conversion runs there via a shared `CIContext` (thread-safe for
/// `createCGImage`). The layer commit runs on main and revalidates the
/// exact attachment token + grant + sequence before touching the layer;
/// the ACK fires only from a successful assignment under that ownership.
/// Session callbacks run after leaving driver serialization (the ack payload
/// is returned, then invoked by the caller).
///
/// No UIKit work ever runs inside driver serialization: the driver only
/// touches lock-protected values and returns; layer mutation happens on
/// main, outside the lock, between take and confirm.
///
/// No production wiring yet: `AppShareMirrorView` embeds this view but the
/// shared store still builds `UnavailableFrameDecoder`, so nothing in the
/// production path constructs or drives a surface.
final class MirrorPictureSurface: UIView {
  /// Actual owning surface token. Captured by every layer commit; a commit
  /// whose token no longer matches the live surface is dropped.
  let surfaceToken = UUID()

  private let driver = MirrorRenderDriver()
  private static let context = CIContext(options: [.cacheIntermediates: false])

  /// Ack sink installed per attach: invoked on main, outside driver
  /// serialization, only after an actually assigned image.
  private var liveAck: ((MirrorRenderDriver.Ack) -> Void)?

  override class var layerClass: AnyClass { CALayer.self }

  /// Attach a grant with its ack sink. Duplicate attach of the same grant
  /// is idempotent: watermark and image kept, no clear scheduled.
  func attach(tag: MirrorPictureGrantTag, onAck: ((MirrorRenderDriver.Ack) -> Void)? = nil) {
    let token = surfaceToken
    liveAck = onAck
    guard driver.attach(tag: tag) else { return }
    let changedToken = driver.currentToken
    DispatchQueue.main.async { [weak self] in
      guard let self, self.surfaceToken == token else { return }
      // Clear the previous picture only when this attach is still the
      // current one: a stale clear must never wipe a replacement.
      guard self.driver.activeGrant == tag, self.driver.currentToken == changedToken else { return }
      self.layer.contents = nil
    }
  }

  /// Conditional revoke: only clears when the expected grant is still the
  /// active one. A stale detach carrying an old grant returns false and
  /// changes nothing, so it can never clear a replacement.
  @discardableResult
  func revoke(expected: MirrorPictureGrantTag) -> Bool {
    let token = surfaceToken
    guard driver.revoke(expected: expected) else { return false }
    let clearedToken = driver.currentToken
    DispatchQueue.main.async { [weak self] in
      guard let self, self.surfaceToken == token else { return }
      guard self.driver.isCleared(token: clearedToken) else { return }
      self.layer.contents = nil
    }
    return true
  }

  /// Offer an owned decoded pixel for the traveling grant. Conversion runs
  /// off-main; a failed conversion counts and preserves the older pending
  /// image without ACKing. Acceptance here schedules at most one main
  /// drain — it is not an ACK. The ACK fires from `drainCommits`, only
  /// after the actual layer assignment under current ownership.
  func renderOffer(pixel: MirrorHEVCDecodedPixel, tag: MirrorPictureGrantTag) {
    let image = CIImage(cvPixelBuffer: pixel.buffer)
    let cg: AnyObject? = Self.context.createCGImage(image, from: image.extent) as AnyObject?
    guard driver.offer(tag: tag, sequence: pixel.sequence, size: pixel.size, image: cg) else { return }
    guard driver.claimDrain() else { return }
    let token = surfaceToken
    DispatchQueue.main.async { [weak self] in
      self?.drainCommits(token: token)
    }
  }

  private func drainCommits(token: UUID) {
    guard surfaceToken == token else { return }
    while let commit = driver.takeCommit() {
      guard driver.checkCommit(commit) else { continue }
      layer.contents = commit.image
      if let ack = driver.confirmCommit(commit) {
        liveAck?(ack)
      } else if !driver.hasPending {
        // Revoked between check and assignment: do not leave a retired
        // image on glass. A superseded commit is overwritten by the next
        // loop turn instead.
        layer.contents = nil
      }
    }
  }

  /// Session grant to traveling tag. The tag travels with every frame; the
  /// sink never rereads the session for a newer grant.
  static func tag(_ grant: MirrorSession.PictureGrant) -> MirrorPictureGrantTag {
    MirrorPictureGrantTag(owner: grant.owner, generation: grant.generation, scope: grant.scope)
  }
}
