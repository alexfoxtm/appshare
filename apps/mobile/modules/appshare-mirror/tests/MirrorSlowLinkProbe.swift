import Foundation

/// Offline probe for MirrorSlowLink: a still desktop, a slow stretch and its
/// clear, a recovering decoder, a reconnect, and a baseline that a slow
/// stretch must not poison. It opens nothing:
///   swiftc apps/mobile/modules/appshare-mirror/ios/MirrorSlowLink.swift \
///     apps/mobile/modules/appshare-mirror/tests/MirrorSlowLinkProbe.swift -o /tmp/slow && /tmp/slow
@main
struct MirrorSlowLinkProbe {
  static var assertions = 0

  static func check(_ condition: Bool, _ label: String) {
    assertions += 1
    precondition(condition, label)
  }

  /// Feeds one sample a second from `start` and returns the last verdict.
  static func run(
    _ rule: inout MirrorSlowLink, from start: Int, count: Int, rtt: Int,
    recovering: Bool = false, sharing: Bool = true
  ) -> Bool {
    var verdict = false
    for index in 0..<count {
      verdict = rule.sample(
        at: start + index * 1_000, rttMillis: rtt, recovering: recovering, sharing: sharing)
    }
    return verdict
  }

  static func main() {
    // A still desktop sends no frames, but its pongs stay fast: the rule has
    // no frame input at all, so ten quiet seconds never read as slow.
    var still = MirrorSlowLink()
    check(!run(&still, from: 0, count: 10, rtt: 20), "a still desktop is not slow")
    check(still.baselineMillis() == 20, "fast samples are the baseline")

    // 20 ms baseline, then 400 ms: slow only after two full seconds.
    var slow = MirrorSlowLink()
    _ = run(&slow, from: 0, count: 5, rtt: 20)
    check(!run(&slow, from: 5_000, count: 1, rtt: 400), "one slow sample is not enough")
    check(!run(&slow, from: 6_000, count: 1, rtt: 400), "still under the dwell")
    check(run(&slow, from: 7_000, count: 1, rtt: 400), "two seconds over the threshold reports slow")

    // Clearing needs three seconds back under the threshold.
    var clear = MirrorSlowLink()
    _ = run(&clear, from: 0, count: 5, rtt: 20)
    _ = run(&clear, from: 5_000, count: 3, rtt: 400)
    check(run(&clear, from: 8_000, count: 1, rtt: 20), "one fast sample does not clear")
    check(run(&clear, from: 9_000, count: 1, rtt: 20), "two fast samples do not clear")
    check(run(&clear, from: 10_000, count: 1, rtt: 20), "still slow before three seconds")
    check(!run(&clear, from: 11_000, count: 1, rtt: 20), "three seconds back under clears")
    check(clear.baselineMillis() == 20, "the slow stretch never entered the baseline")

    // A recovering decoder is repairing its own loss, not a slow link.
    var recovering = MirrorSlowLink()
    _ = run(&recovering, from: 0, count: 5, rtt: 20)
    check(
      !run(&recovering, from: 5_000, count: 5, rtt: 2_000, recovering: true),
      "a recovering decoder is never slow")
    check(!recovering.isSlow, "recovery leaves no verdict")

    // A reconnect resets the episode: no carry-over of dwell or baseline.
    var reconnect = MirrorSlowLink()
    _ = run(&reconnect, from: 0, count: 5, rtt: 20)
    check(run(&reconnect, from: 5_000, count: 3, rtt: 400), "slow before the reconnect")
    check(!run(&reconnect, from: 8_000, count: 1, rtt: 400, sharing: false), "leaving clears")
    check(reconnect.baselineMillis() == 0, "a reconnect drops the baseline")
    check(!run(&reconnect, from: 9_000, count: 2, rtt: 400), "the dwell starts over after a reconnect")
    _ = run(&reconnect, from: 11_000, count: 20, rtt: 20)
    check(run(&reconnect, from: 31_000, count: 3, rtt: 400), "and reports again after it")

    // A long slow stretch must not raise the threshold that judges it.
    var poisoned = MirrorSlowLink()
    _ = run(&poisoned, from: 0, count: 5, rtt: 20)
    _ = run(&poisoned, from: 5_000, count: 30, rtt: 1_000)
    _ = run(&poisoned, from: 35_000, count: 3, rtt: 20)
    check(poisoned.baselineMillis() == 20, "thirty slow seconds are not a baseline")
    check(run(&poisoned, from: 38_000, count: 2, rtt: 300), "300 ms is still slow after the stretch")

    // A route whose ordinary round trip is high is not slow against itself.
    var remote = MirrorSlowLink()
    check(!run(&remote, from: 0, count: 10, rtt: 500), "a steady 500 ms route is not slow")
    check(remote.baselineMillis() == 500, "its own round trip is the baseline")

    print("MIRROR SLOW LINK PROBE: \(assertions) assertions passed")
  }
}
