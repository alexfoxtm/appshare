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
    check(policy.fastFloor == .seconds(2), "two second fast floor")
    check(policy.overlayCost() == .unknown, "default cost unknown")
    check(policy.allowsOverlayRetry(.unknown) && policy.allowsOverlayRetry(.unmetered), "unknown and unmetered allow")
    check(!policy.allowsOverlayRetry(.metered), "metered denies")

    // A stable link's first drop is immediate; later tries are the old steps.
    var curved = MirrorReconnectPolicy()
    curved.delay = { .seconds($0) }
    check(curved.waitBefore(attempt: 1, stableLink: true) == .zero, "stable drop at once")
    check(curved.waitBefore(attempt: 2, stableLink: true) == .seconds(2), "then the old curve")
    check(curved.waitBefore(attempt: 3, stableLink: true) == .seconds(3), "the old curve continues")
    check(curved.waitBefore(attempt: 1, stableLink: false) == .seconds(1), "unstable keeps 1 s")
    check(curved.waitBefore(attempt: 2, stableLink: false) == .seconds(2), "unstable keeps 2 s")

    // Fast retries are held to the floor, and the floor is injectable.
    let clock = ContinuousClock()
    let zero = clock.now
    check(policy.fastRetryAllowed(now: zero, lastFast: nil), "first fast retry is free")
    check(!policy.fastRetryAllowed(now: zero.advanced(by: .milliseconds(1_999)), lastFast: zero),
      "a hair under two seconds is refused")
    check(policy.fastRetryAllowed(now: zero.advanced(by: .seconds(2)), lastFast: zero),
      "exactly two seconds is allowed")
    var patient = MirrorReconnectPolicy()
    patient.fastFloor = .seconds(5)
    check(!patient.fastRetryAllowed(now: zero.advanced(by: .seconds(4)), lastFast: zero),
      "a wider floor is honored")
    check(patient.fastRetryAllowed(now: zero.advanced(by: .seconds(5)), lastFast: zero),
      "the wider floor releases at five")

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
