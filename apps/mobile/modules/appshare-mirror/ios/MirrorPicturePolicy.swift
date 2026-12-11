import Foundation

/// The binding policy for the Apple mirror picture (W3).
///
/// One surface instance owns one live picture at a time. The active grant is
/// captured at attach and travels with every inbound frame through the
/// ingress; the policy never rereads a newer grant at the sink. A pixel is
/// accepted only when:
/// - its grant equals the currently attached grant, and
/// - its sequence is strictly greater than the last accepted sequence
///   (first pixel of a grant accepts any sequence).
///
/// Revoke or replacement clears the active grant and the sequence watermark:
/// no old picture is accepted afterwards, and a new grant starts its own
/// strictly increasing sequence. Readiness (`shouldAck`) is reported exactly
/// once per accepted pixel by the caller after actual surface acceptance;
/// the policy itself never reports sharing, first frame, or pixels.
///
/// Traveling grant tag. Mirrors `MirrorSession.PictureGrant` (owner, local
/// share generation, host picture scope) without importing the session, so
/// the policy compiles in the macOS offline harness and the iOS target.
/// Convert at the seam: `tag(sessionGrant)` on attach/offer, never reread.
struct MirrorPictureGrantTag: Equatable {
  var owner: Int
  var generation: Int
  var scope: String
}

/// No UIKit, no main actor, no locks held while awaiting: the ingress owns
/// this value on its own queue and hops to main only for the owned ACK.
struct MirrorPicturePolicy: Equatable {
  /// The grant this surface currently owns. Nil means revoked/detached.
  private(set) var activeGrant: MirrorPictureGrantTag?
  /// Last accepted sequence under the active grant. Nil before the first.
  private(set) var lastSequence: UInt64?
  /// Counters for offline proof (not production signals).
  private(set) var acceptedCount = 0
  private(set) var rejectedStaleCount = 0
  private(set) var rejectedSequenceCount = 0

  /// Attach a new grant. Replaces any previous grant: old pixels are
  /// rejected from here on, and the sequence watermark restarts.
  /// Idempotent: re-attaching the same grant returns false and keeps the
  /// watermark (no reset, no image loss).
  @discardableResult
  mutating func attach(grant: MirrorPictureGrantTag) -> Bool {
    guard activeGrant != grant else { return false }
    activeGrant = grant
    lastSequence = nil
    return true
  }

  /// Revoke the current picture. Clears the grant and the watermark; every
  /// later offer is rejected until the next attach.
  mutating func revokeAll() {
    activeGrant = nil
    lastSequence = nil
  }

  /// Conditional revoke: only clears when the expected grant is still the
  /// active one. A stale detach carrying an old grant returns false and
  /// changes nothing, so it can never clear a replacement.
  @discardableResult
  mutating func revoke(expected: MirrorPictureGrantTag) -> Bool {
    guard activeGrant == expected else { return false }
    revokeAll()
    return true
  }

  /// Unconditional revoke (teardown paths that own the whole surface).
  /// Prefer `revoke(expected:)` wherever a replacement may have landed.
  mutating func revoke() {
    revokeAll()
  }

  /// Offer a decoded pixel for the traveling grant. Returns true only when
  /// the surface should accept it (and then ACK exactly once).
  mutating func offer(grant: MirrorPictureGrantTag, sequence: UInt64) -> Bool {
    guard let active = activeGrant, active == grant else {
      rejectedStaleCount += 1
      return false
    }
    if let last = lastSequence, sequence <= last {
      rejectedSequenceCount += 1
      return false
    }
    lastSequence = sequence
    acceptedCount += 1
    return true
  }
}
