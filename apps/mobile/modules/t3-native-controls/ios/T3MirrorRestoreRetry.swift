import Foundation

/// Bounded retry budget for restoring the window orientation after the focused
/// rotation owner releases it. T3MirrorOrientationView performs the UIKit
/// requests and timers; this type only decides whether another one is due.
struct MirrorRestoreRetry: Equatable {
  /// Geometry requests per restore cycle, including the first.
  static let attemptLimit = 3
  /// A pop or rotation animation needs time to settle before asking again.
  static let interval: TimeInterval = 0.3

  private(set) var isRestoring = false
  private(set) var attempts = 0

  /// Whether another geometry request is inside the limit.
  var canAttempt: Bool { isRestoring && attempts < Self.attemptLimit }

  /// The focused owner released the window while it held the rotation grant.
  mutating func begin() {
    isRestoring = true
    attempts = 0
  }

  /// The orientation is allowed or restored, an owner re-entered, or the
  /// binding changed hands: no restore is owed anymore.
  mutating func finish() {
    isRestoring = false
    attempts = 0
  }

  /// A scene activation reconciles from a fresh budget: requests made while
  /// the scene was inactive could not run, and geometry may now apply.
  mutating func activated() {
    guard isRestoring else { return }
    attempts = 0
  }

  /// Consumes one request. False when the limit is spent.
  mutating func attempt() -> Bool {
    guard canAttempt else { return false }
    attempts += 1
    return true
  }
}
