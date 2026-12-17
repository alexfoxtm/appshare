import Foundation

// Offline probe for the Mirror double-tap detector. It opens no socket,
// starts no shell and touches no user data:
//   swiftc apps/mobile/modules/appshare-mirror/ios/MirrorGeometry.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorPinch.swift \
//     apps/mobile/modules/appshare-mirror/tests/MirrorDoubleTapProbe.swift \
//     -o /tmp/MirrorDoubleTapProbe && /tmp/MirrorDoubleTapProbe
//
// MirrorDoubleTap is the real production model the view delegates to: the
// detector only ever sees taps the existing touch classifier committed as
// taps. The view is a UIKit/ExpoModulesCore subclass and cannot be
// instantiated by an offline swiftc probe, so its wiring is not audited here.

@main
private struct MirrorDoubleTapProbe {
  static func main() {
    aSingleTapIsNotADouble()
    twoQuickCloseTapsCompleteADouble()
    aCompletingTapConsumesThePair()
    aLateSecondTapStartsAFreshPair()
    theTimeoutIsInclusive()
    aFarSecondTapStartsAFreshPair()
    theSlopIsInclusive()
    cancelForgetsTheFirstTap()
    degeneratePositionsNeverComplete()
    aBackwardsClockStartsAFreshPair()
    print("PASS mirror double-tap: tap/double/pair rules")
  }

  // MARK: - Expectations

  private static func expect(_ condition: Bool, _ message: @autoclosure () -> String) {
    precondition(condition, message())
  }

  private static func detector(
    timeoutMs: Int64 = MirrorDoubleTap.timeoutMs, slop: Double = MirrorDoubleTap.slop
  ) -> MirrorDoubleTap {
    MirrorDoubleTap(timeoutMs: timeoutMs, slop: slop)
  }

  // MARK: - Double-tap

  private static func aSingleTapIsNotADouble() {
    expect(!detector().tap(x: 100, y: 200, nowMs: 1_000), "one tap is not a double")
  }

  private static func twoQuickCloseTapsCompleteADouble() {
    let doubleTap = detector()
    expect(!doubleTap.tap(x: 100, y: 200, nowMs: 1_000), "first tap arms, never completes")
    expect(doubleTap.tap(x: 104, y: 203, nowMs: 1_150), "quick close second tap completes")
  }

  private static func aCompletingTapConsumesThePair() {
    let doubleTap = detector()
    expect(!doubleTap.tap(x: 100, y: 200, nowMs: 1_000), "first tap arms")
    expect(doubleTap.tap(x: 100, y: 200, nowMs: 1_100), "second tap completes")
    // A triple tap is tap, double, tap — never double, double.
    expect(!doubleTap.tap(x: 100, y: 200, nowMs: 1_200), "third tap re-arms")
    expect(doubleTap.tap(x: 100, y: 200, nowMs: 1_300), "fourth tap completes again")
  }

  private static func aLateSecondTapStartsAFreshPair() {
    let doubleTap = detector(timeoutMs: 300)
    expect(!doubleTap.tap(x: 100, y: 200, nowMs: 1_000), "first tap arms")
    expect(!doubleTap.tap(x: 100, y: 200, nowMs: 1_301), "a late tap re-arms, never completes")
    expect(doubleTap.tap(x: 100, y: 200, nowMs: 1_400), "the fresh pair still completes")
  }

  private static func theTimeoutIsInclusive() {
    let doubleTap = detector(timeoutMs: 300)
    expect(!doubleTap.tap(x: 100, y: 200, nowMs: 1_000), "first tap arms")
    expect(doubleTap.tap(x: 100, y: 200, nowMs: 1_300), "the boundary millisecond still completes")
  }

  private static func aFarSecondTapStartsAFreshPair() {
    let doubleTap = detector(slop: 24)
    expect(!doubleTap.tap(x: 100, y: 200, nowMs: 1_000), "first tap arms")
    expect(!doubleTap.tap(x: 200, y: 200, nowMs: 1_100), "a far tap re-arms, never completes")
    expect(doubleTap.tap(x: 204, y: 200, nowMs: 1_200), "the fresh pair still completes")
  }

  private static func theSlopIsInclusive() {
    let doubleTap = detector(slop: 24)
    expect(!doubleTap.tap(x: 100, y: 200, nowMs: 1_000), "first tap arms")
    expect(doubleTap.tap(x: 124, y: 200, nowMs: 1_100), "the boundary point still completes")
  }

  private static func cancelForgetsTheFirstTap() {
    let doubleTap = detector()
    expect(!doubleTap.tap(x: 100, y: 200, nowMs: 1_000), "first tap arms")
    doubleTap.cancel()
    expect(!doubleTap.tap(x: 100, y: 200, nowMs: 1_100), "a cancelled pair never completes")
  }

  private static func degeneratePositionsNeverComplete() {
    let doubleTap = detector()
    expect(!doubleTap.tap(x: 100, y: 200, nowMs: 1_000), "first tap arms")
    for bad in [
      (Double.nan, 200.0), (100.0, Double.nan),
      (Double.infinity, 200.0), (100.0, -Double.infinity),
    ] {
      expect(
        !doubleTap.tap(x: bad.0, y: bad.1, nowMs: 1_100),
        "a degenerate second tap (\(bad.0), \(bad.1)) must not complete")
    }
  }

  private static func aBackwardsClockStartsAFreshPair() {
    let doubleTap = detector()
    expect(!doubleTap.tap(x: 100, y: 200, nowMs: 1_000), "first tap arms")
    expect(!doubleTap.tap(x: 100, y: 200, nowMs: 999), "a backwards clock re-arms, never completes")
  }
}
