import Foundation

/// The bounded picture-loss state of one attached Mirror picture.
///
/// A short loss (iOS screenshot, notification panel, app-switcher preview,
/// call banner, window blur) keeps the grant instead of revoking it: the same
/// owner/grant binding stays while frames may stall waiting for a keyframe.
/// An explicit close, a real background, or the bound expiring ends it. A
/// repeated loss never extends the bound, and time is injected so offline
/// vectors prove every transition.
///
/// The bound is the Terminal one (120 s), shared with the Galaxy
/// implementation, so a hidden picture never holds the Mac stream longer on
/// one platform than the other.
struct MirrorPictureSuspension {
  enum Resume: Equatable {
    case resumed
    case expired
  }

  /// The one policy bound, shared with HomeTerminalSuspension and Galaxy.
  static let bound: TimeInterval = 120

  /// Monotonic seconds that keep counting while the process is frozen.
  static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

  private var since: TimeInterval?
  /// The one loss already outlived its bound. Terminal until `clear()`: the
  /// caller ends the picture, and no later event may resume it.
  private var ended = false

  var isSuspended: Bool { since != nil }

  /// Whether the loss is over. The grant must be ended, never resumed.
  var isEnded: Bool { ended }

  /// Starts the one bounded suspension. Returns false for a repeat, or once
  /// this loss has ended.
  mutating func suspend(now: TimeInterval) -> Bool {
    guard since == nil, !ended else { return false }
    since = now
    return true
  }

  func remaining(now: TimeInterval) -> TimeInterval {
    guard let since, !ended else { return 0 }
    return max(Self.bound - (now - since), 0)
  }

  func expired(now: TimeInterval) -> Bool {
    if ended { return true }
    guard let since else { return false }
    return now - since >= Self.bound
  }

  /// Marks the loss ended once its bound passed. Only the first true may end
  /// the picture: a second call, a repeat before the bound, and a call on a
  /// cleared or already-ended loss all return false.
  mutating func expire(now: TimeInterval) -> Bool {
    guard since != nil, !ended, expired(now: now) else { return false }
    since = nil
    ended = true
    return true
  }

  /// Ends the suspension. `.expired` means the bound passed: the caller must
  /// end the picture instead of resuming it, and every later call keeps
  /// saying so until a new attach clears the loss.
  mutating func resume(now: TimeInterval) -> Resume {
    if ended { return .expired }
    guard let since else { return .resumed }
    let expired = now - since >= Self.bound
    self.since = nil
    if expired { ended = true }
    return expired ? .expired : .resumed
  }

  mutating func clear() {
    since = nil
    ended = false
  }
}
