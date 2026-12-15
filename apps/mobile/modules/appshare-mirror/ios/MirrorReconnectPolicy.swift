import Foundation

/// What the OS has told us about the cost of the overlay path; none is wired yet.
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
  /// Backoff before attempt n; the jittered 1, 2, 4, 8, 15 s curve.
  var delay: (Int) -> Duration = { attempt in
    .milliseconds(MirrorReconnectPolicy.delayMillis(attempt: attempt, jitter: Double.random(in: -1...1)))
  }
  var overlayCost: () -> MirrorOverlayCost = { .unknown }
  /// No OS metered source is wired yet; the default only denies a known metered path.
  var allowsOverlayRetry: (MirrorOverlayCost) -> Bool = { $0 != .metered }

  /// The base curve 1, 2, 4, 8, 15 s with `jitter` in -1...1 scaling it by at
  /// most ±20 %. Values outside that range clamp, so a caller cannot widen it.
  static func delayMillis(attempt: Int, jitter: Double) -> Int {
    let base = (1...4).contains(attempt) ? 1000 << (attempt - 1) : 15_000
    return Int(Double(base) * (1 + max(-1, min(1, jitter)) * 0.2))
  }
}
