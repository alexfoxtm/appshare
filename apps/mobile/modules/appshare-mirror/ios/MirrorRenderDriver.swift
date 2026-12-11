import Foundation

/// Real renderer-driver logic for the Apple mirror picture (W3 R2).
///
/// No UIKit, no main actor, no session: the owning view assigns the image
/// on main and confirms; the driver owns the grant/sequence/slot/ack
/// contract. The macOS offline harness tests this file directly with a
/// stand-in image object; production passes `CGImage`.
///
/// Contract:
/// - One latest bounded UI slot: `offer` replaces the pending image (the
///   older image is released by the replace); per-offer main jobs are never
///   queued — at most one scheduled drain exists (`claimDrain`), so a
///   blocked main thread accumulates nothing.
/// - ACK from actual assignment only: `offer` never reports readiness. The
///   caller assigns the taken image to the layer, then `confirmCommit`
///   revalidates the exact attachment token + grant + sequence and returns
///   the ack payload only when the assignment is still current. The caller
///   invokes the session ack outside this lock.
/// - Revoke and attachment are exact: duplicate attach of the same grant is
///   idempotent (watermark kept, image kept); a stale revoke/cleanup
///   carrying an old grant can never clear the replacement.
/// - Failed conversion counts and preserves: a nil image leaves the policy
///   and the pending slot untouched, so a rejected/failed newer conversion
///   never clears an older accepted image and never ACKs.
/// - No sync UIKit work from private serialization: every method only
///   touches lock-protected values and returns. Layer mutation happens on
///   main, outside the lock, between `takeCommit` and `confirmCommit`.
final class MirrorRenderDriver {
  struct Commit {
    let grant: MirrorPictureGrantTag
    let sequence: UInt64
    let size: MirrorGeometry.Size
    let image: AnyObject
    let token: UInt64
  }

  struct Ack {
    let grant: MirrorPictureGrantTag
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

  /// Attach a grant. Idempotent: re-attaching the same grant returns false
  /// and keeps the watermark and the shown image.
  @discardableResult
  func attach(tag: MirrorPictureGrantTag) -> Bool {
    lock.withLock {
      guard policy.activeGrant != tag else { return false }
      _ = policy.attach(grant: tag)
      pending = nil
      attachToken &+= 1
      return true
    }
  }

  /// Revoke only when the expected grant is still the active one. A stale
  /// detach carrying an old grant returns false and changes nothing.
  @discardableResult
  func revoke(expected: MirrorPictureGrantTag) -> Bool {
    lock.withLock {
      guard policy.activeGrant == expected else { return false }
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

  /// Offer an already-converted image. False when conversion failed (nil),
  /// the grant is stale, or the sequence is not newer. True means accepted
  /// for render — not an ACK. The ACK comes from `confirmCommit` after the
  /// actual layer assignment.
  @discardableResult
  func offer(tag: MirrorPictureGrantTag, sequence: UInt64, size: MirrorGeometry.Size, image: AnyObject?) -> Bool {
    lock.withLock {
      guard let image else {
        _conversionFailures += 1
        return false
      }
      guard policy.offer(grant: tag, sequence: sequence) else { return false }
      pending = Commit(grant: tag, sequence: sequence, size: size, image: image, token: attachToken)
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

  /// Pre-assignment check on main: the commit must still be current before
  /// touching the layer.
  func checkCommit(_ commit: Commit) -> Bool {
    lock.withLock {
      commit.token == attachToken
        && policy.activeGrant == commit.grant
        && policy.lastSequence == commit.sequence
    }
  }

  /// Post-assignment confirmation: returns the ack payload only when the
  /// assignment is still the current attachment + grant + sequence. The
  /// caller invokes the session ack outside this lock.
  func confirmCommit(_ commit: Commit) -> Ack? {
    lock.withLock {
      guard commit.token == attachToken,
        policy.activeGrant == commit.grant,
        policy.lastSequence == commit.sequence
      else {
        drainScheduled = pending != nil
        return nil
      }
      _confirmedAcks += 1
      drainScheduled = pending != nil
      return Ack(grant: commit.grant, sequence: commit.sequence, size: commit.size)
    }
  }
}
