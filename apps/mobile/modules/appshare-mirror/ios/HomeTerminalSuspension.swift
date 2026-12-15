import Foundation

/// The bounded foreground-loss state of one already opened Home Terminal.
///
/// A short loss (notification panel, app switcher preview, call banner) keeps
/// the owner instead of ending it: the same claim, attachment and link stay,
/// while input is off. An explicit close, a locked display, or the bound
/// expiring ends it. A repeated loss never extends the bound, and time is
/// injected so offline vectors prove every transition.
struct HomeTerminalSuspension {
  enum Resume: Equatable {
    case resumed
    case expired
  }

  /// The one policy bound, shared with the Galaxy implementation. The Mac
  /// keeps the non-resumable PTY only while this link stays open, so a hidden
  /// Terminal never holds it longer.
  static let bound: TimeInterval = 120

  /// Monotonic seconds that keep counting while the process is frozen.
  /// `systemUptime` excludes device sleep, so it is only used while the
  /// display is unlocked; a lock is a final exit.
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

  /// Ends the suspension. `.expired` means the bound passed while the process
  /// was frozen: the caller must end the owner instead of resuming it.
  mutating func resume(now: TimeInterval) -> Resume {
    guard let since else { return .resumed }
    let expired = now - since >= Self.bound
    self.since = nil
    return expired ? .expired : .resumed
  }

  mutating func clear() {
    since = nil
  }

  /// A locked display is never a suspension. iOS reports the lock as
  /// protected data becoming unavailable; a real background is a final exit
  /// and never reaches this decision.
  static func isLocked(protectedDataAvailable: Bool) -> Bool {
    !protectedDataAvailable
  }
}
