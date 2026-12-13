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

/// Holds one pending image and metadata for the latest confirmed assignment.
/// The main thread owns layer mutation. The lock covers attachment, sequence
/// and drain ownership across the decoder and main queues.
final class MirrorRenderDriver: @unchecked Sendable {
  struct Commit {
    let grant: MirrorPictureGrantTag
    let nonce: UInt64
    let sequence: UInt64
    let size: MirrorGeometry.Size
    let image: AnyObject
  }

  struct Ack {
    let grant: MirrorPictureGrantTag
    let nonce: UInt64
    let sequence: UInt64
    let size: MirrorGeometry.Size
  }

  private let lock = NSLock()
  private var policy = MirrorPicturePolicy()
  private var attachToken: UInt64?
  private var pending: Commit?
  private var ready: Ack?
  private var drainScheduled = false
  private var _conversionFailures = 0
  private var _confirmedAcks = 0

  var conversionFailures: Int { lock.withLock { _conversionFailures } }
  var confirmedAcks: Int { lock.withLock { _confirmedAcks } }
  var hasPending: Bool { lock.withLock { pending != nil } }
  var activeGrant: MirrorPictureGrantTag? { lock.withLock { policy.activeGrant } }
  /// Adopt the ingress nonce. A duplicate bind preserves the existing image.
  @discardableResult
  func bind(tag: MirrorPictureGrantTag, nonce: UInt64) -> Bool {
    lock.withLock {
      if policy.activeGrant == tag, attachToken == nonce { return false }
      policy.revokeAll()
      _ = policy.attach(grant: tag)
      pending = nil
      ready = nil
      attachToken = nonce
      return true
    }
  }

  /// A stale cleanup cannot clear a replacement.
  @discardableResult
  func revoke(expectedTag: MirrorPictureGrantTag, expectedNonce: UInt64) -> Bool {
    lock.withLock {
      guard policy.activeGrant == expectedTag, attachToken == expectedNonce else { return false }
      policy.revokeAll()
      pending = nil
      ready = nil
      attachToken = nil
      return true
    }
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
      pending = Commit(grant: tag, nonce: nonce, sequence: sequence, size: size, image: image)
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
      commit.nonce == attachToken
        && policy.activeGrant == commit.grant
        && policy.lastSequence == commit.sequence
    }
  }

  /// Keep only the last confirmed assignment for when the host becomes ready.
  @discardableResult
  func confirmCommit(_ commit: Commit) -> Ack? {
    lock.withLock {
      guard commit.nonce == attachToken, policy.activeGrant == commit.grant,
        policy.lastSequence == commit.sequence
      else { return nil }
      _confirmedAcks += 1
      let ack = Ack(grant: commit.grant, nonce: commit.nonce, sequence: commit.sequence, size: commit.size)
      ready = ack
      return ack
    }
  }

  func takeReadyCandidate() -> Ack? {
    lock.withLock {
      guard let ready, isLatest(ready) else { return nil }
      self.ready = nil
      return ready
    }
  }

  func deferReadyCandidate(_ ack: Ack) {
    lock.withLock {
      guard isLatest(ack), ready == nil else { return }
      ready = ack
    }
  }

  /// A rehost is not a presentation: drop the cached assignment so the next
  /// acknowledgement requires a fresh commit under the new host.
  func discardReadyCandidate() {
    lock.withLock { ready = nil }
  }

  private func isLatest(_ ack: Ack) -> Bool {
    ack.nonce == attachToken && policy.activeGrant == ack.grant && policy.lastSequence == ack.sequence
  }

  /// Superseded commits count toward the same budget as successful ones.
  /// Keep the claim for the successor turn, or release it when the slot is empty.
  func drainTurn(_ apply: (Commit) -> Void) -> Bool {
    for _ in 0..<4 {
      guard let commit = takeCommit() else { return false }
      apply(commit)
    }
    return lock.withLock {
      if pending != nil { return true }
      drainScheduled = false
      return false
    }
  }
}
