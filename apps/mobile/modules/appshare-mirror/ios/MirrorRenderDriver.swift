import Foundation

/// Whether an assigned layer image counts as ready. Pure logic; the surface
/// feeds it UIKit-derived values on main, the offline harness feeds test
/// values. Distinguishes assignment on an eligible attached layer (always
/// allowed under current ownership) from physical display (never claimed):
/// the ready ACK requires a hosted, visible, non-zero layer and a
/// non-zero pixel. An unhosted or zero-size surface assigns but never ACKs.
struct MirrorLayerEligibility {
  var hosted: Bool // window != nil && superview != nil
  var visible: Bool // !isHidden && alpha > 0
  var width: Double // view bounds
  var height: Double
  var pixelWidth: Double // accepted pixel size
  var pixelHeight: Double

  var allowsReady: Bool {
    hosted && visible && width > 0 && height > 0 && pixelWidth > 0 && pixelHeight > 0
  }
}

/// Real renderer-driver logic for the Apple mirror (W3).
///
/// No UIKit, no main actor, no session: the owning view assigns the image on
/// main and confirms; the driver owns the grant/sequence/slot/ack contract.
/// The macOS offline harness tests this file directly with a stand-in image
/// object; production passes `CGImage`.
///
/// Contract:
/// - One attachment identity: every successful bind mints a fresh nonce.
///   Offers, commits and ACKs carry it; anything with a stale nonce is
///   rejected. A rebind of the same grant after revoke is a new attachment,
///   so media, cleanup and ACKs from the old attachment can never act on
///   the new one — even across a same-grant rehost.
/// - Duplicate bind of the currently attached grant is idempotent (returns
///   the current nonce, keeps watermark and image).
/// - One latest bounded UI slot: `offer` replaces the pending image (the
///   older image is released by the replace); per-offer main jobs are never
///   queued — at most one scheduled drain exists (`claimDrain`), so a
///   blocked main thread accumulates nothing.
/// - ACK from actual assignment only: `offer` never reports readiness. The
///   caller assigns the taken image to the layer, then `confirmCommit`
///   revalidates the exact token + nonce + grant + sequence and returns the
///   ack payload only when the assignment is still current. The caller
///   invokes the session ack outside this lock.
/// - Revoke is exact: only the currently attached (grant, nonce) pair
///   clears. A stale detach returns false and changes nothing.
/// - Failed conversion counts and preserves: a nil image leaves the policy
///   and the pending slot untouched, so a rejected/failed newer conversion
///   never clears an older accepted image and never ACKs.
/// - No sync UIKit work from private serialization: every method only
///   touches lock-protected values and returns. Layer mutation happens on
///   main, outside the lock, between take and confirm.
final class MirrorRenderDriver {
  struct Commit {
    let grant: MirrorPictureGrantTag
    let nonce: UInt64
    let sequence: UInt64
    let size: MirrorGeometry.Size
    let image: AnyObject
    let token: UInt64
  }

  struct Ack {
    let grant: MirrorPictureGrantTag
    let nonce: UInt64
    let sequence: UInt64
    let size: MirrorGeometry.Size
  }

  private let lock = NSLock()
  private var policy = MirrorPicturePolicy()
  private var attachToken: UInt64 = 0
  private var pending: Commit?
  private var drainScheduled = false
  private var _conversionFailures = 0
  private var _confirmedAcks = 0

  var conversionFailures: Int { lock.withLock { _conversionFailures } }
  var confirmedAcks: Int { lock.withLock { _confirmedAcks } }
  var hasPending: Bool { lock.withLock { pending != nil } }
  var activeGrant: MirrorPictureGrantTag? { lock.withLock { policy.activeGrant } }
  var currentToken: UInt64 { lock.withLock { attachToken } }
  /// The current attachment nonce, adopted from the lifecycle owner's bind.
  /// Revoke advances it past the revoked nonce so outstanding commits fail
  /// their checks; the next bind adopts the lifecycle's fresh nonce.
  var attachmentNonce: UInt64 { lock.withLock { attachToken } }

  /// Bind a grant under an attachment nonce minted by the lifecycle owner
  /// (`MirrorIngressAdmission`). Idempotent: rebinding the current
  /// (grant, nonce) pair returns false and keeps the watermark and image.
  /// Otherwise adopts the new attachment: drops the pending image,
  /// restarts the watermark and records the nonce, so media, cleanup and
  /// ACKs from the old attachment can never act on the new one — even
  /// across a same-grant rehost, which carries a fresh nonce.
  @discardableResult
  func bind(tag: MirrorPictureGrantTag, nonce: UInt64) -> Bool {
    lock.withLock {
      if policy.activeGrant == tag, attachToken == nonce { return false }
      policy.revokeAll()
      _ = policy.attach(grant: tag)
      pending = nil
      attachToken = nonce
      return true
    }
  }

  /// Revoke only when the expected (grant, nonce) pair is still the current
  /// attachment. A stale detach returns false and changes nothing, so it
  /// can never clear a replacement — including a same-grant rehost, which
  /// carries a fresh nonce.
  @discardableResult
  func revoke(expectedTag: MirrorPictureGrantTag, expectedNonce: UInt64) -> Bool {
    lock.withLock {
      guard policy.activeGrant == expectedTag, attachToken == expectedNonce else { return false }
      policy.revokeAll()
      pending = nil
      attachToken &+= 1
      return true
    }
  }

  /// True only while revoked (no active grant) at exactly this token: a
  /// stale cleanup whose token no longer matches must not clear the layer.
  func isCleared(token: UInt64) -> Bool {
    lock.withLock { policy.activeGrant == nil && attachToken == token }
  }

  /// Offer an already-converted image for an attachment. False when the
  /// conversion failed (nil), the nonce is stale, the grant is stale, or
  /// the sequence is not newer. True means accepted for render — not an
  /// ACK. The ACK comes from `confirmCommit` after the actual layer
  /// assignment.
  @discardableResult
  func offer(
    tag: MirrorPictureGrantTag, nonce: UInt64,
    sequence: UInt64, size: MirrorGeometry.Size, image: AnyObject?
  ) -> Bool {
    lock.withLock {
      guard let image else {
        _conversionFailures += 1
        return false
      }
      guard nonce == attachToken else { return false }
      guard policy.offer(grant: tag, sequence: sequence) else { return false }
      pending = Commit(grant: tag, nonce: nonce, sequence: sequence, size: size, image: image, token: attachToken)
      return true
    }
  }

  /// Claim exactly one main drain. True means the caller must schedule one
  /// drain; further offers only replace the slot until it runs.
  func claimDrain() -> Bool {
    lock.withLock {
      guard pending != nil, !drainScheduled else { return false }
      drainScheduled = true
      return true
    }
  }

  /// Take the latest pending commit for layer assignment. Nil releases the
  /// scheduled drain.
  func takeCommit() -> Commit? {
    lock.withLock {
      guard let commit = pending else {
        drainScheduled = false
        return nil
      }
      pending = nil
      return commit
    }
  }

  /// Pre-assignment check on main: the commit must still be the current
  /// attachment, grant and latest sequence before touching the layer.
  func checkCommit(_ commit: Commit) -> Bool {
    lock.withLock {
      commit.token == attachToken
        && commit.nonce == attachToken
        && policy.activeGrant == commit.grant
        && policy.lastSequence == commit.sequence
    }
  }

  /// Post-assignment confirmation: returns the ack payload only when the
  /// assignment is still the current attachment, grant and latest sequence.
  /// The caller invokes the session ack outside this lock.
  func confirmCommit(_ commit: Commit) -> Ack? {
    lock.withLock {
      guard commit.token == attachToken,
        commit.nonce == attachToken,
        policy.activeGrant == commit.grant,
        policy.lastSequence == commit.sequence
      else {
        drainScheduled = pending != nil
        return nil
      }
      _confirmedAcks += 1
      drainScheduled = pending != nil
      return Ack(grant: commit.grant, nonce: commit.nonce, sequence: commit.sequence, size: commit.size)
    }
  }
}
