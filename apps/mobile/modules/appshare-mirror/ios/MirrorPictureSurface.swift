import CoreImage
import CoreVideo
import UIKit

/// The real native picture renderer for the Apple mirror (W3).
///
/// Owns one `CALayer` contents image derived from the accepted owned pixel.
/// One-or-bounded latest slot: only the latest accepted pixel is retained;
/// older or stale pixels are dropped, never shown. Lifecycle and callback
/// ownership is tied to the captured `PictureGrant` and the actual owning
/// surface token (`surfaceToken`): no old picture is accepted after revoke
/// or replacement.
///
/// Threading: `offer` runs on the ingress/decoder callback queue (never the
/// main actor, never under a session lock). Pixel-to-image conversion runs
/// there via a shared `CIContext` (thread-safe for `createCGImage`). The
/// layer commit hops to main and revalidates the token + grant before
/// touching the layer, so a revoke between conversion and commit cannot
/// show a retired picture. The caller ACKs (`surfaceAccepted`) only after
/// this surface reports acceptance.
///
/// No production wiring yet: `AppShareMirrorView` embeds this view but the
/// shared store still builds `UnavailableFrameDecoder`, so nothing in the
/// production path constructs or drives a surface.
final class MirrorPictureSurface: UIView {
  /// Actual owning surface token. Captured by every layer commit; a commit
  /// whose token no longer matches the live surface is dropped.
  let surfaceToken = UUID()

  private let state = MirrorPictureSurfaceState()
  private static let context = CIContext(options: [.cacheIntermediates: false])

  override class var layerClass: AnyClass { CALayer.self }

  /// Attach a new grant. Clears the shown picture only when the grant
  /// actually changes; a repeat attach of the same grant keeps the image.
  func attach(grant: MirrorSession.PictureGrant) {
    attach(tag: MirrorPictureSurface.tag(grant))
  }

  func attach(tag: MirrorPictureGrantTag) {
    let token = surfaceToken
    let changed = state.attach(grant: tag)
    guard changed else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self, self.surfaceToken == token else { return }
      self.state.verifyAttached { owned in
        guard owned else { return }
        self.layer.contents = nil
      }
    }
  }

  /// Revoke the current picture. Drops the grant, the watermark and the
  /// retained pixel; the layer is cleared on main under the token.
  func revoke() {
    let token = surfaceToken
    state.revoke()
    DispatchQueue.main.async { [weak self] in
      guard let self, self.surfaceToken == token else { return }
      self.layer.contents = nil
    }
  }

  /// Offer an owned decoded pixel for the traveling grant. Returns true only
  /// when this surface accepted it (grant current, sequence newer). On
  /// acceptance the layer commit is scheduled on main under the token; the
  /// caller must ACK exactly once via `surfaceAccepted` after true.
  @discardableResult
  func offer(pixel: MirrorHEVCDecodedPixel, grant: MirrorSession.PictureGrant) -> Bool {
    offer(pixel: pixel, tag: Self.tag(grant))
  }

  /// Tag-level offer for the traveling grant. Returns true only when this
  /// surface accepted it (grant current, sequence newer).
  @discardableResult
  func offer(pixel: MirrorHEVCDecodedPixel, tag: MirrorPictureGrantTag) -> Bool {
    guard state.offer(grant: tag, sequence: pixel.sequence) else { return false }
    // Convert off-main: CIContext is safe to use from this queue.
    let image = CIImage(cvPixelBuffer: pixel.buffer)
    guard let cg = Self.context.createCGImage(image, from: image.extent) else {
      return false
    }
    let token = surfaceToken
    DispatchQueue.main.async { [weak self] in
      guard let self, self.surfaceToken == token else { return }
      self.state.verify(grant: tag, sequence: pixel.sequence) { owned in
        guard owned else { return }
        self.layer.contents = cg
      }
    }
    return true
  }

  /// Session grant to traveling tag. The tag travels with every frame; the
  /// sink never rereads the session for a newer grant.
  static func tag(_ grant: MirrorSession.PictureGrant) -> MirrorPictureGrantTag {
    MirrorPictureGrantTag(owner: grant.owner, generation: grant.generation, scope: grant.scope)
  }
}

/// Serialized surface state. Never touches UIKit; the view hops to main only
/// for the layer commit, which revalidates the traveling grant and the
/// latest accepted sequence under this state.
private final class MirrorPictureSurfaceState {
  private let queue = DispatchQueue(label: "appshare.mirror.picture-surface")
  private var policy = MirrorPicturePolicy()

  /// Returns true when the grant actually changed (layer must clear).
  func attach(grant: MirrorPictureGrantTag) -> Bool {
    queue.sync {
      let changed = policy.activeGrant != grant
      policy.attach(grant: grant)
      return changed
    }
  }

  func revoke() {
    queue.sync {
      policy.revoke()
    }
  }

  func offer(grant: MirrorPictureGrantTag, sequence: UInt64) -> Bool {
    queue.sync {
      policy.offer(grant: grant, sequence: sequence)
    }
  }

  /// Commit-time revalidation on main: the grant must still be the active
  /// one and the sequence must still be the latest accepted. A revoke or a
  /// newer accept between conversion and commit fails this check, so no
  /// retired picture is ever shown.
  func verify(grant: MirrorPictureGrantTag, sequence: UInt64, body: (Bool) -> Void) {
    queue.sync {
      guard policy.activeGrant == grant, policy.lastSequence == sequence else {
        body(false)
        return
      }
      body(true)
    }
  }

  func verifyAttached(body: (Bool) -> Void) {
    queue.sync {
      body(policy.activeGrant != nil)
    }
  }
}
