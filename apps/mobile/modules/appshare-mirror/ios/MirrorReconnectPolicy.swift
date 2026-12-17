import Foundation

/// What the OS has told us about the cost of the overlay path.
enum MirrorOverlayCost {
  case unknown, unmetered, metered
}

/// The reconnect bounds and backoff of one Mirror session. Every value is
/// injectable so the probe runs the same decision code on virtual time.
struct MirrorReconnectPolicy {
  /// Attempts allowed in one retry window, including the first.
  var maxAttempts = 5
  /// How long a link must stay up before its drops start a fresh window.
  var stableAfter: Duration = .seconds(30)
  /// The shortest gap between two fast retries in one window.
  var fastFloor: Duration = .seconds(2)
  /// Backoff before attempt n; the jittered 1, 2, 4, 8, 15 s curve.
  var delay: (Int) -> Duration = { attempt in
    .milliseconds(MirrorReconnectPolicy.delayMillis(attempt: attempt, jitter: Double.random(in: -1...1)))
  }
  var overlayCost: () -> MirrorOverlayCost = { .unknown }
  /// The session fills `overlayCost` from the path monitor; by default only a
  /// known metered path is denied.
  var allowsOverlayRetry: (MirrorOverlayCost) -> Bool = { $0 != .metered }

  /// The wait before retry `attempt`. A link that stayed up for `stableAfter`
  /// retries its first drop at once; every later try keeps the old curve.
  func waitBefore(attempt: Int, stableLink: Bool) -> Duration {
    stableLink && attempt == 1 ? .zero : delay(attempt)
  }

  /// Whether a path change at `now` may fire an armed wait now: one fast
  /// retry per change and never more often than `fastFloor`.
  func fastRetryAllowed(now: ContinuousClock.Instant, lastFast: ContinuousClock.Instant?) -> Bool {
    guard let lastFast else { return true }
    return lastFast.duration(to: now) >= fastFloor
  }

  /// The base curve 1, 2, 4, 8, 15 s with `jitter` in -1...1 scaling it by at
  /// most ±20 %. Values outside that range clamp, so a caller cannot widen it.
  static func delayMillis(attempt: Int, jitter: Double) -> Int {
    let base = (1...4).contains(attempt) ? 1000 << (attempt - 1) : 15_000
    return Int(Double(base) * (1 + max(-1, min(1, jitter)) * 0.2))
  }
}
