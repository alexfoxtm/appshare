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
/// The same grant travels from header admission to surface acknowledgement.
/// Window shares additionally bind the consumed offer and the one approved source.
struct MirrorPictureGrantTag: Equatable {
  var owner: Int
  var generation: Int
  var scope: String
  var request: String?
  var windowId: UInt32?
  /// The display this picture was accepted for. Nil for a window picture,
  /// whose identity is its window id. A screen grant outlives neither of the
  /// two identities the catalog gave it: a replacement display under the
  /// same scope is a different picture, never a continuation.
  var display: String?
}

extension MirrorMirrorGrant {
  /// Whether this catalog still names the exact picture a grant was accepted
  /// for. Display and picture scope are one identity: a reused scope on
  /// another display admits nothing.
  func names(_ grant: MirrorPictureGrantTag) -> Bool {
    display == grant.display && pictureScope == grant.scope
  }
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
