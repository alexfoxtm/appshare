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

  var isSuspended: Bool { since != nil }

  /// Starts the one bounded suspension. Returns false for a repeat.
  mutating func suspend(now: TimeInterval) -> Bool {
    guard since == nil else { return false }
    since = now
    return true
  }

  func remaining(now: TimeInterval) -> TimeInterval {
    guard let since else { return 0 }
    return max(Self.bound - (now - since), 0)
  }

  func expired(now: TimeInterval) -> Bool {
    guard let since else { return false }
    return now - since >= Self.bound
  }

  /// Ends the suspension. `.expired` means the bound passed: the caller must
  /// revoke instead of resuming.
  mutating func resume(now: TimeInterval) -> Resume {
    guard let since else { return .resumed }
    let expired = now - since >= Self.bound
    self.since = nil
    return expired ? .expired : .resumed
  }

  mutating func clear() {
    since = nil
  }
}
