import Foundation

/// The one-frame hold a replaced picture leaves on its surface while the next
/// one opens.
///
/// A window or display switch revokes the old grant before the new one draws.
/// Instead of blanking the layer, the surface keeps exactly the frame it
/// already has - dimmed, never interactive - until the first frame of the new
/// picture replaces it, or until the opening's own deadline passes. The hold
/// is one frame and one deadline: a repeat never extends it, and a lost grant,
/// another owner or a passed deadline releases it.
///
/// The same decisions are proven offline here and in the Android
/// `MirrorOpeningHoldTest`; time is injected so nothing sleeps.
struct MirrorOpeningHold {
  enum Decision: Equatable {
    /// Nothing is held and nothing changed.
    case idle
    /// A held frame stays on screen.
    case hold
    /// The held frame must go now.
    case release
  }

  /// A frame is held right now.
  private(set) var isHolding = false
  /// The connection the held frame belongs to. Only that same live owner may
  /// keep it.
  private var owner: Int?
  /// The opening's own deadline, as monotonic seconds. The hold never
  /// outlives it.
  private var deadline: TimeInterval?

  /// Whether a replaced picture may be held at all: there is a frame, the
  /// surface is on screen with the app in front, and the next grant belongs to
  /// the same live connection. Another Mac (a new owner) never inherits it.
  static func admits(
    previousOwner: Int?, nextOwner: Int, hasPicture: Bool, appActive: Bool, hosted: Bool
  ) -> Bool {
    guard let previousOwner, hasPicture, appActive, hosted else { return false }
    return previousOwner == nextOwner
  }

  /// Starts the one hold. False when one is already held (a repeat) or the
  /// deadline already passed, in which case nothing is kept.
  mutating func begin(owner: Int, deadline: TimeInterval) -> Bool {
    guard !isHolding, deadline > 0 else { return false }
    isHolding = true
    self.owner = owner
    self.deadline = deadline
    return true
  }

  /// One later look at the live connection. Holding continues only for the
  /// same owner and before the deadline; a lost grant or another owner
  /// releases it. The deadline only ever shortens.
  mutating func keep(ingressOwner: Int?, remaining: TimeInterval?) -> Decision {
    guard isHolding else { return .idle }
    guard let owner, ingressOwner == owner else { return release() }
    if let remaining {
      deadline = min(deadline ?? remaining, remaining)
      if remaining <= 0 { return release() }
    }
    return .hold
  }

  /// The new picture drew: the hold is over and its frame was replaced.
  mutating func drawn() -> Decision { release() }

  /// Ends the hold without deciding anything else. Always safe to call: a hold
  /// that was not active changes nothing, so a late release can never clear a
  /// picture it does not own.
  @discardableResult
  mutating func release() -> Decision {
    guard isHolding else { return .idle }
    isHolding = false
    owner = nil
    deadline = nil
    return .release
  }
}
