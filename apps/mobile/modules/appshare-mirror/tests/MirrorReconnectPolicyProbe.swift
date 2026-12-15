import Foundation

/// Offline probe for MirrorReconnectPolicy and the MirrorRemoteLiveness
/// silence bound that feeds it. It opens nothing:
///   swiftc apps/mobile/modules/appshare-mirror/ios/MirrorReconnectPolicy.swift \
///     apps/mobile/modules/appshare-mirror/ios/MirrorRemoteLiveness.swift \
///     apps/mobile/modules/appshare-mirror/tests/MirrorReconnectPolicyProbe.swift -o /tmp/policy && /tmp/policy
@main
struct MirrorReconnectPolicyProbe {
  static var assertions = 0

  static func check(_ condition: Bool, _ label: String) {
    assertions += 1
    precondition(condition, label)
  }

  static func main() {
    let curve = (1...6).map { MirrorReconnectPolicy.delayMillis(attempt: $0, jitter: 0) }
    check(curve == [1_000, 2_000, 4_000, 8_000, 15_000, 15_000], "1/2/4/8/15 s curve")
    check(MirrorReconnectPolicy.delayMillis(attempt: 0, jitter: 0) == 15_000, "attempt 0 caps")

    check(MirrorReconnectPolicy.delayMillis(attempt: 1, jitter: 1) == 1_200, "positive jitter")
    check(MirrorReconnectPolicy.delayMillis(attempt: 1, jitter: -1) == 800, "negative jitter")
    check(MirrorReconnectPolicy.delayMillis(attempt: 1, jitter: 9) == 1_200, "jitter clamps high")
    check(MirrorReconnectPolicy.delayMillis(attempt: 1, jitter: -9) == 800, "jitter clamps low")
    check(MirrorReconnectPolicy.delayMillis(attempt: 2, jitter: 1) == 2_400, "attempt 2 jitter")
    check(MirrorReconnectPolicy.delayMillis(attempt: 5, jitter: 1) == 18_000, "cap jitter")

    let policy = MirrorReconnectPolicy()
    check(policy.maxAttempts == 5, "five attempts")
    check(policy.stableAfter == .seconds(30), "thirty second stable window")
    check(policy.overlayCost() == .unknown, "default cost unknown")
    check(policy.allowsOverlayRetry(.unknown) && policy.allowsOverlayRetry(.unmetered), "unknown and unmetered allow")
    check(!policy.allowsOverlayRetry(.metered), "metered denies")

    var denied = MirrorReconnectPolicy()
    denied.allowsOverlayRetry = { _ in false }
    check(!denied.allowsOverlayRetry(.unmetered), "policy is injectable")

    // The silence bound follows the worst recent round trip, and each sample
    // stops widening it once it is older than the lifetime.
    var link = MirrorRemoteLiveness(now: 0)
    let slow = link.ping(at: 0)
    link.pong(slow, at: 5)
    let later = link.ping(at: 6)
    link.pong(later, at: 9)
    let fast = link.ping(at: 34)
    link.pong(fast, at: 35)
    check(link.silenceLimit(at: 35) == 20, "recent worst round trip widens the bound")
    check(link.silenceLimit(at: 36) == 12, "an expired sample stops widening the bound")
    check(link.silenceLimit(at: 40) == 8, "all expired samples fall back to the floor")

    print("RECONNECT POLICY PROBE: \(assertions) assertions passed")
  }
}
