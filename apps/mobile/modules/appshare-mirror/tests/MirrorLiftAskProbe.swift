import Foundation

// Offline probe for the one keyframe ask after a pinch settles sharper than
// fit and for the shared kind-44 floor (the iOS port of the reviewed Android
// lanes). It opens no socket, starts no shell and touches no user data:
//   swiftc apps/mobile/modules/appshare-mirror/ios/MirrorGeometry.swift \
//     apps/mobile/modules/appshare-mirror/ios/MirrorPinch.swift \
//     apps/mobile/modules/appshare-mirror/tests/MirrorLiftAskProbe.swift \
//     -o "${TMPDIR:-/tmp}/MirrorLiftAskProbe" && "${TMPDIR:-/tmp}/MirrorLiftAskProbe"
//
// MirrorLiftAsk and MirrorKeyframeThrottle are the real production decisions
// the view and the session drive; each vector mirrors the Kotlin
// MirrorLiftAskTest / MirrorKeyframeThrottleTest.

@main
private struct MirrorLiftAskProbe {
  static func main() {
    oneAskPerSettledPinchAboveFit()
    noAskWhenTheSettleIsAtFit()
    aNewStrokeOrCancelDropsTheAsk()
    asksKeepTheOneSecondFloor()
    aThrottledAskDoesNotBlockTheNextSettle()
    anEarlyTakeIsConsumedNotReArmed()
    oneWritePerWindowPerPicture()
    aLiftIsDroppedInsideTheWindowButARecoveryWaits()
    aSecondRecoveryKeepsTheFirstOpening()
    aWaitBelongsToItsPicture()
    aLateWakeStartsTheWindowAtTheActualWrite()
    aNewGrantIsANewInterruption()
    retiringDropsTheWaitingRecoveryButKeepsTheWindow()
    theIntervalIsConfigurable()
    print(
      "PASS mirror lift ask and floor: 400 ms settle, one ask per settle above fit, "
        + "cancel drops it, one kind-44 write a second, a lift never takes a recovery's opening")
  }

  // MARK: - Expectations

  private static func expect(_ condition: Bool, _ message: @autoclosure () -> String) {
    precondition(condition, message())
  }

  // MARK: - The lift decision (vectors mirroring MirrorLiftAskTest.kt)

  private static func oneAskPerSettledPinchAboveFit() {
    let lift = MirrorLiftAsk()
    expect(lift.settled(2.0, now: 1_000) == 400, "a settle above fit asks 400 ms later")
    // A second settle while the first ask is pending keeps the first.
    expect(
      lift.settled(3.0, now: 1_100) == nil,
      "a second settle while the first ask is pending must keep the first")
    expect(lift.take(now: 1_400), "the ask goes out at its deadline")
    // The ask is one-shot: the same settle never asks twice.
    expect(!lift.take(now: 1_401), "a consumed ask must never re-arm")
  }

  private static func noAskWhenTheSettleIsAtFit() {
    let lift = MirrorLiftAsk()
    expect(
      lift.settled(MirrorGeometry.minZoom, now: 1_000) == nil,
      "at fit there is nothing to sharpen")
    expect(!lift.take(now: 1_400), "no ask was pending")
    // A settle back at fit also drops an ask pending from an earlier one.
    expect(lift.settled(1.5, now: 2_000) == 400, "above fit asks again")
    expect(
      lift.settled(MirrorGeometry.minZoom, now: 2_100) == nil,
      "a settle back at fit must drop the pending ask")
    expect(!lift.take(now: 2_400), "the dropped ask must not go out")
  }

  private static func aNewStrokeOrCancelDropsTheAsk() {
    let lift = MirrorLiftAsk()
    expect(lift.settled(2.0, now: 1_000) == 400, "a settle above fit asks")
    // A new touch, a three-finger cancel, a hidden view or a lost route.
    lift.cancel()
    expect(!lift.take(now: 1_400), "a cancelled ask must not go out")
    // The next settle is free to ask again.
    expect(lift.settled(2.0, now: 1_500) == 400, "the next settle offers a fresh ask")
    expect(lift.take(now: 1_900), "the fresh ask goes out")
  }

  private static func asksKeepTheOneSecondFloor() {
    let lift = MirrorLiftAsk()
    expect(lift.settled(2.0, now: 0) == 400, "the first ask is the plain settle delay")
    expect(lift.take(now: 400), "the first ask goes out")
    // A settle 100 ms after the ask: the delay stretches to the floor
    // instead of asking inside it.
    expect(
      lift.settled(2.0, now: 500) == 900,
      "inside the floor the delay stretches to one second after the last ask")
    expect(lift.take(now: 1_400), "the stretched ask goes out at the floor")
    // Past the floor the plain settle delay is back.
    expect(lift.settled(2.0, now: 2_000) == 400, "past the floor the plain delay is back")
    expect(lift.take(now: 2_400), "the ask goes out")
  }

  private static func aThrottledAskDoesNotBlockTheNextSettle() {
    let lift = MirrorLiftAsk()
    expect(lift.settled(2.0, now: 0) == 400, "a settle above fit asks")
    expect(lift.take(now: 400), "the ask goes out")
    // Cancelled before its stretched deadline: nothing was asked.
    expect(lift.settled(2.0, now: 500) == 900, "the next settle stretches to the floor")
    lift.cancel()
    expect(!lift.take(now: 1_400), "the cancelled ask must not go out")
    // The floor still counts from the ask that did go out.
    expect(
      lift.settled(2.0, now: 600) == 800,
      "the floor counts from the last ask that went out, not the cancelled one")
    expect(lift.take(now: 1_400), "the ask goes out once the floor allows it")
  }

  /// The Kotlin `take` consumes a pending ask even when it runs early; the
  /// next settle is what offers another. Mirrored here because the view's
  /// dispatch can fire before the deadline under load.
  private static func anEarlyTakeIsConsumedNotReArmed() {
    let lift = MirrorLiftAsk()
    expect(lift.settled(2.0, now: 0) == 400, "a settle above fit asks")
    expect(!lift.take(now: 399), "an early run asks nothing")
    expect(!lift.take(now: 400), "the early take consumed the ask; it is never re-armed")
  }

  // MARK: - The shared kind-44 floor (vectors mirroring MirrorKeyframeThrottleTest.kt)

  /// Milliseconds as the monotonic nanosecond clock the writer passes.
  private static func at(_ ms: UInt64) -> UInt64 {
    ms * 1_000_000
  }

  private static func oneWritePerWindowPerPicture() {
    let throttle = MirrorKeyframeThrottle<Int>()
    expect(
      throttle.offer(grant: 1, reason: .recovery, now: at(0)) == .write,
      "the first ask writes")
    expect(
      throttle.offer(grant: 1, reason: .lift, now: at(999)) == .drop,
      "a lift inside the window is dropped")
    expect(
      throttle.offer(grant: 1, reason: .lift, now: at(1_000)) == .write,
      "the opening admits the next write")
  }

  private static func aLiftIsDroppedInsideTheWindowButARecoveryWaits() {
    let throttle = MirrorKeyframeThrottle<Int>()
    expect(
      throttle.offer(grant: 1, reason: .lift, now: at(0)) == .write,
      "the lift wrote")
    // The lift wrote; a recovery inside the window owns the next opening.
    expect(
      throttle.offer(grant: 1, reason: .recovery, now: at(100)) == .wait(at: at(1_000)),
      "a recovery inside the window keeps the next opening")
    // A lift at the opening can never take it from the waiting recovery.
    expect(
      throttle.offer(grant: 1, reason: .lift, now: at(1_000)) == .drop,
      "a lift can never take a recovery's opening")
    expect(
      throttle.offer(grant: 1, reason: .recovery, now: at(1_000)) == .write,
      "the recovery delivers at the opening")
    // That write started a new window.
    expect(
      throttle.offer(grant: 1, reason: .lift, now: at(1_500)) == .drop,
      "the new window holds the lift")
    expect(
      throttle.offer(grant: 1, reason: .recovery, now: at(2_000)) == .write,
      "the next opening admits the recovery")
  }

  private static func aSecondRecoveryKeepsTheFirstOpening() {
    let throttle = MirrorKeyframeThrottle<Int>()
    expect(
      throttle.offer(grant: 1, reason: .recovery, now: at(0)) == .write,
      "the first recovery writes")
    expect(
      throttle.offer(grant: 1, reason: .recovery, now: at(200)) == .wait(at: at(1_000)),
      "a second recovery keeps that opening")
    expect(
      throttle.offer(grant: 1, reason: .recovery, now: at(400)) == .wait(at: at(1_000)),
      "a third recovery keeps it too")
    // The opening delivers once; a further recovery starts the next window.
    expect(
      throttle.offer(grant: 1, reason: .recovery, now: at(1_000)) == .write,
      "the opening delivers once")
    expect(
      throttle.offer(grant: 1, reason: .recovery, now: at(1_000)) == .wait(at: at(2_000)),
      "a further recovery starts the next window")
  }

  private static func aWaitBelongsToItsPicture() {
    let throttle = MirrorKeyframeThrottle<Int>()
    expect(
      throttle.offer(grant: 1, reason: .recovery, now: at(0)) == .write,
      "picture one writes")
    expect(
      throttle.offer(grant: 1, reason: .recovery, now: at(100)) == .wait(at: at(1_000)),
      "picture one waits for its opening")
    // Another picture has its own floor and is not covered by this wait.
    expect(
      throttle.offer(grant: 2, reason: .recovery, now: at(100)) == .write,
      "picture two writes at once")
    expect(
      throttle.offer(grant: 2, reason: .recovery, now: at(200)) == .wait(at: at(1_100)),
      "picture two waits for its own opening")
    // The first picture's opening still belongs to it.
    expect(
      throttle.offer(grant: 1, reason: .recovery, now: at(1_000)) == .write,
      "picture one's opening still belongs to it")
  }

  private static func aLateWakeStartsTheWindowAtTheActualWrite() {
    let throttle = MirrorKeyframeThrottle<Int>()
    expect(
      throttle.offer(grant: 1, reason: .recovery, now: at(0)) == .write,
      "the first recovery writes")
    expect(
      throttle.offer(grant: 1, reason: .recovery, now: at(100)) == .wait(at: at(1_000)),
      "the second waits for the opening")
    // The scheduled wake ran late: the window runs from the write, not the
    // opening it missed.
    expect(
      throttle.offer(grant: 1, reason: .recovery, now: at(1_500)) == .write,
      "a late wake writes at the actual time")
    expect(
      throttle.offer(grant: 1, reason: .lift, now: at(2_000)) == .drop,
      "the window now runs from that write")
    expect(
      throttle.offer(grant: 1, reason: .lift, now: at(2_500)) == .write,
      "the next opening admits the lift")
  }

  private static func aNewGrantIsANewInterruption() {
    let throttle = MirrorKeyframeThrottle<Int>()
    expect(
      throttle.offer(grant: 1, reason: .recovery, now: at(0)) == .write,
      "picture one writes")
    expect(
      throttle.offer(grant: 2, reason: .recovery, now: at(100)) == .write,
      "a new grant writes at once")
    expect(
      throttle.offer(grant: 2, reason: .recovery, now: at(200)) == .wait(at: at(1_100)),
      "the new grant keeps its own window")
  }

  private static func retiringDropsTheWaitingRecoveryButKeepsTheWindow() {
    let throttle = MirrorKeyframeThrottle<Int>()
    expect(
      throttle.offer(grant: 1, reason: .recovery, now: at(0)) == .write,
      "the first recovery writes")
    expect(
      throttle.offer(grant: 1, reason: .recovery, now: at(200)) == .wait(at: at(1_000)),
      "a recovery waits for the opening")
    // Before retiring, a lift can never take the recovery's opening.
    expect(
      throttle.offer(grant: 1, reason: .lift, now: at(999)) == .drop,
      "the waiting recovery owns the opening")
    throttle.retire()
    // The waiting recovery is gone...
    expect(
      throttle.offer(grant: 1, reason: .lift, now: at(1_000)) == .write,
      "retiring drops the waiting recovery")
    // ...but the floor still counts from the write that went out.
    expect(
      throttle.offer(grant: 1, reason: .lift, now: at(1_001)) == .drop,
      "the window survives the retire")
  }

  private static func theIntervalIsConfigurable() {
    let fast = MirrorKeyframeThrottle<Int>(minInterval: 100)
    expect(
      fast.offer(grant: 1, reason: .recovery, now: 0) == .write,
      "the first ask writes")
    expect(
      fast.offer(grant: 1, reason: .lift, now: 50) == .drop,
      "a lift inside the shorter window is dropped")
    expect(
      fast.offer(grant: 1, reason: .lift, now: 100) == .write,
      "the shorter opening admits it")
  }
}
