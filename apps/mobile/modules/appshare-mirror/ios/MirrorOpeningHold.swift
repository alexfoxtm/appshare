import Foundation

/// The one-frame hold a replaced picture leaves on its surface while the next
/// one opens.
///
/// A display switch revokes the old grant before the new one draws. Instead of
/// blanking the layer, the surface keeps exactly the frame it already has -
/// dimmed, never interactive - until the first frame of the new picture
/// replaces it, or until the opening's own deadline passes. The hold is one
/// frame and one deadline: a repeat never extends it, and a lost grant,
/// another owner or a passed deadline releases it.
///
/// A window switch never reaches this hold: a window can be asked for only
/// while nothing is shared, so its connection is already closed and the old
/// picture is gone before the new window opens. Only the display switch keeps
/// a picture to hold.
///
/// The same decisions are proven offline here and in the Android
/// `MirrorOpeningHoldTest`.
struct MirrorOpeningHold {
  enum Decision: Equatable {
    /// Nothing is held and nothing changed.
    case idle
    /// The held frame must go now.
    case release
  }

  /// A frame is held right now.
  private(set) var isHolding = false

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
  mutating func begin(deadline: TimeInterval) -> Bool {
    guard !isHolding, deadline > 0 else { return false }
    isHolding = true
    return true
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
    return .release
  }
}
