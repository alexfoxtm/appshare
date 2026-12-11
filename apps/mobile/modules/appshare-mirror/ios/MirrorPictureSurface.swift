import CoreImage
import CoreVideo
import UIKit

/// The real native picture renderer for the Apple mirror (W3).
///
/// Owns one `CALayer` contents image derived from the accepted owned pixel.
/// One latest bounded UI slot (`MirrorRenderDriver`): only the latest
/// accepted image is retained and at most one main drain is scheduled, so a
/// blocked main thread accumulates no image or pixel backlog. Lifecycle and
/// callback ownership is tied to the captured attachment identity
/// (grant tag + nonce): no old picture is accepted, assigned or ACKed after
/// revoke or replacement — including across a same-grant rehost, which
/// carries a fresh nonce.
///
/// Threading and ordering: ownership transitions (`attach`, `revoke`) run
/// on main and clear the layer synchronously in the transition — no queued
/// clear block can ever blank a replacement afterwards. `renderOffer` runs
/// on the ingress/decoder callback queue (never the main actor, never
/// under a session lock); pixel-to-image conversion runs there via a shared
/// `CIContext` (thread-safe). The layer commit also runs on main, so
/// ownership changes and actual layer assignment are serialized on one
/// executor; a stale queued drain finds nothing to take. The main drain
/// yields back to the run loop after a bounded number of assignments. The
/// ACK fires only from an actual assignment that is still current AND on an
/// eligible layer (hosted, visible, non-zero with a non-zero pixel);
/// assignment on an attached layer is distinguished from physical display,
/// which is never claimed. Session callbacks run after leaving driver
/// serialization (the ack payload is returned, then invoked by the caller).
///
/// No sync UIKit work ever runs inside driver serialization: the driver
/// only touches lock-protected values and returns; layer mutation happens
/// on main, outside the lock, between take and confirm.
///
/// No production wiring yet: the view hosts this surface but the shared
/// store still builds `UnavailableFrameDecoder`, so nothing in the
/// production path constructs or drives a surface.
final class MirrorPictureSurface: UIView {
  /// Actual owning surface token. Captured by every layer commit; a commit
  /// whose token no longer matches the live surface is dropped.
  let surfaceToken = UUID()

  private let driver = MirrorRenderDriver()
  private static let context = CIContext(options: [.cacheIntermediates: false])

  /// Ack sink, installed once per attachment by the lifecycle owner. Only
  /// replaced when the attachment actually changes (F1): a duplicate bind
  /// of the same attachment leaves the sink untouched, so hosting the view
  /// can never silently disable the ACK.
  private var liveAck: ((MirrorRenderDriver.Ack) -> Void)?

  override class var layerClass: AnyClass { CALayer.self }

  /// Bind an attachment. Must run on main: ownership transitions and the
  /// layer clear are synchronous in the transition, serialized with the
  /// main-thread drain. Duplicate bind of the current (grant, nonce) pair
  /// is idempotent: watermark, image and ack sink kept.
  func attach(tag: MirrorPictureGrantTag, nonce: UInt64, onAck: ((MirrorRenderDriver.Ack) -> Void)? = nil) {
    dispatchPrecondition(condition: .onQueue(.main))
    let changed = driver.bind(tag: tag, nonce: nonce)
    if changed {
      liveAck = onAck
      // Synchronous clear in the transition: no delayed block can blank a
      // replacement afterwards (F2). Assignment of the new attachment's
      // pixels follows through the normal drain.
      layer.contents = nil
    } else if liveAck == nil {
      liveAck = onAck
    }
  }

  /// Conditional revoke. Must run on main. Only clears when the expected
  /// (grant, nonce) pair is still the current attachment; a stale detach
  /// returns false and changes nothing. The layer clear is synchronous.
  @discardableResult
  func revoke(expectedTag: MirrorPictureGrantTag, expectedNonce: UInt64) -> Bool {
    dispatchPrecondition(condition: .onQueue(.main))
    guard driver.revoke(expectedTag: expectedTag, expectedNonce: expectedNonce) else { return false }
    layer.contents = nil
    return true
  }

  /// Current attachment nonce for the lifecycle owner to carry into offers,
  /// cleanup and ACK validation.
  var attachmentNonce: UInt64 { driver.attachmentNonce }

  /// Offer an owned decoded pixel for an attachment. Conversion runs
  /// off-main; a failed conversion counts and preserves the older pending
  /// image without ACKing. Acceptance here schedules at most one main
  /// drain — it is not an ACK. The ACK fires from `drainCommits`, only
  /// after the actual layer assignment under current ownership.
  func renderOffer(pixel: MirrorHEVCDecodedPixel, tag: MirrorPictureGrantTag, nonce: UInt64) {
    let image = CIImage(cvPixelBuffer: pixel.buffer)
    let cg: AnyObject? = Self.context.createCGImage(image, from: image.extent) as AnyObject?
    guard driver.offer(tag: tag, nonce: nonce, sequence: pixel.sequence, size: pixel.size, image: cg) else { return }
    guard driver.claimDrain() else { return }
    let token = surfaceToken
    DispatchQueue.main.async { [weak self] in
      self?.drainCommits(token: token)
    }
  }

  /// Re-run a pending drain, e.g. after the view is hosted. Bounded and
  /// idempotent: without a pending commit it releases the drain flag.
  func redrain() {
    let token = surfaceToken
    if driver.hasPending, driver.claimDrain() {
      DispatchQueue.main.async { [weak self] in
        self?.drainCommits(token: token)
      }
    }
  }

  private func drainCommits(token: UUID) {
    guard surfaceToken == token else { return }
    // Bounded per main turn with yielding: sustained arrivals cannot keep
    // this loop running without returning to the run loop.
    var assigned = 0
    while let commit = driver.takeCommit() {
      guard driver.checkCommit(commit) else { continue }
      layer.contents = commit.image
      if let ack = driver.confirmCommit(commit), isReadyEligible(pixelSize: ack.size) {
        liveAck?(ack)
      } else if !driver.hasPending {
        // Revoked between check and assignment, and nothing newer is
        // queued: do not leave a retired image on glass. A superseded
        // commit is overwritten by the next loop turn instead.
        layer.contents = nil
      }
      assigned += 1
      if assigned >= 4, driver.hasPending {
        let next = surfaceToken
        DispatchQueue.main.async { [weak self] in
          self?.drainCommits(token: next)
        }
        return
      }
    }
  }

  /// Ready eligibility on main: hosted (in a window and in a superview),
  /// visible and non-zero, with a non-zero pixel. Assignment on the
  /// attached layer happens regardless; only the ready ACK is gated.
  private func isReadyEligible(pixelSize: MirrorGeometry.Size) -> Bool {
    let eligible = MirrorLayerEligibility(
      hosted: window != nil && superview != nil,
      visible: !isHidden && alpha > 0,
      width: Double(bounds.width),
      height: Double(bounds.height),
      pixelWidth: pixelSize.width,
      pixelHeight: pixelSize.height)
    return eligible.allowsReady
  }

  /// Session grant to traveling tag. The tag travels with every frame; the
  /// sink never rereads the session for a newer grant.
  static func tag(_ grant: MirrorSession.PictureGrant) -> MirrorPictureGrantTag {
    MirrorPictureGrantTag(owner: grant.owner, generation: grant.generation, scope: grant.scope)
  }
}
