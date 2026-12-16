import Foundation

/// Offline proof for the Mirror touch feedback marks: what is drawn, where,
/// and for how long. No view and no clock of its own: every event carries its
/// time, like a frame would. The cases mirror MirrorTouchFeedbackTest.kt on
/// Android so both platforms keep the same rules and numbers.
@main
struct MirrorTouchFeedbackProbe {
  static var assertions = 0

  static func check(_ condition: Bool, _ label: String) {
    assertions += 1
    precondition(condition, label)
  }

  static func at(_ x: Double, _ y: Double) -> MirrorGeometry.Point {
    MirrorGeometry.Point(x: x, y: y)
  }

  static func main() {
    aTapDrawsOneRippleOnlyForItsLength()
    aSecondaryTapIsDistinctAndItsSecondRippleStartsLater()
    aHoldRingFollowsTheFingerTightensOnDragAndFadesAfterRelease()
    aSecondHoldEndsTheFirstAndTheNewestOwnsMoveAndDrag()
    moveAndDragWithoutAHoldDrawNothing()
    clearDropsEveryMarkAtOnce()
    reducedMotionKeepsABriefStaticMarkAndDropsTheSecondRipple()
    print("PASS mirror touch feedback: ripple, secondary, hold, drag, clear, reduce motion (\(assertions) assertions)")
  }

  private static func aTapDrawsOneRippleOnlyForItsLength() {
    let feedback = MirrorTouchFeedback()
    feedback.tap(at: at(10, 20), now: 1_000)

    check(feedback.ripples.count == 1, "one ripple")
    check(feedback.ripples[0].kind == .primary, "a tap is primary")
    check(feedback.ripples[0].at == at(10, 20), "at the touch")
    check(feedback.isActive, "active while the ripple lives")

    feedback.tick(now: 1_479)
    check(feedback.ripples.count == 1, "still there one ms before its end")
    feedback.tick(now: 1_480)
    check(feedback.ripples.isEmpty, "expired exactly at its end")
    // Expired means idle: the layer has no reason to animate another mark.
    check(!feedback.isActive, "idle after expiry")
  }

  private static func aSecondaryTapIsDistinctAndItsSecondRippleStartsLater() {
    let feedback = MirrorTouchFeedback()
    feedback.secondaryTap(at: at(5, 6), now: 1_000)

    check(feedback.ripples.count == 2, "secondary draws two ripples")
    check(feedback.ripples.allSatisfy { $0.kind == .secondary }, "both are secondary")
    check(feedback.ripples[0].start == 1_000, "the first starts now")
    check(feedback.ripples[1].start == 1_000 + feedback.secondaryDelay, "the second trails")

    // The trailing ripple keeps it alive past the first one's end.
    feedback.tick(now: 1_480)
    check(feedback.ripples.count == 1, "only the trailing ripple remains")
    feedback.tick(now: 1_570)
    check(!feedback.isActive, "idle after the trailing ripple")
  }

  private static func aHoldRingFollowsTheFingerTightensOnDragAndFadesAfterRelease() {
    let feedback = MirrorTouchFeedback()
    feedback.beginHold(at: at(10, 10), now: 100)
    guard let hold = feedback.holds.first else {
      check(false, "a hold exists")
      return
    }
    check(hold.at == at(10, 10), "the ring starts at the press")
    check(hold.dragAt == nil, "no drag yet")

    feedback.moveHold(at: at(30, 40))
    check(hold.at == at(30, 40), "the ring follows the finger")

    feedback.beginDrag(now: 200)
    check(hold.dragAt == 200, "the drag tightens at its first sample")
    // A later drag sample does not restart the tighten.
    feedback.beginDrag(now: 260)
    check(hold.dragAt == 200, "the tighten keeps its first time")

    feedback.endHold(now: 300)
    check(hold.endAt == 300, "the release ends the ring")
    feedback.tick(now: 300 + feedback.holdFade - 1)
    check(!feedback.holds.isEmpty, "still fading one ms before the end")
    feedback.tick(now: 300 + feedback.holdFade)
    check(!feedback.isActive, "idle after the fade")
  }

  private static func aSecondHoldEndsTheFirstAndTheNewestOwnsMoveAndDrag() {
    let feedback = MirrorTouchFeedback()
    feedback.beginHold(at: at(1, 1), now: 0)
    feedback.beginHold(at: at(2, 2), now: 100)

    check(feedback.holds[0].endAt == 100, "the new hold ends the old one")
    feedback.moveHold(at: at(9, 9))
    feedback.beginDrag(now: 150)
    check(feedback.holds[1].at == at(9, 9), "only the newest follows the finger")
    check(feedback.holds[1].dragAt == 150, "only the newest tightens")
    check(feedback.holds[0].dragAt == nil, "the ended ring never tightens")
  }

  private static func moveAndDragWithoutAHoldDrawNothing() {
    let feedback = MirrorTouchFeedback()
    feedback.beginDrag(now: 10)
    feedback.moveHold(at: at(4, 4))
    feedback.endHold(now: 20)

    check(!feedback.isActive, "no hold, no mark")
  }

  private static func clearDropsEveryMarkAtOnce() {
    let feedback = MirrorTouchFeedback()
    feedback.tap(at: at(1, 1), now: 0)
    feedback.beginHold(at: at(2, 2), now: 0)
    feedback.beginDrag(now: 50)
    feedback.clear()

    check(!feedback.isActive, "clear leaves nothing active")
    check(feedback.ripples.isEmpty, "no ripple survives")
    check(feedback.holds.isEmpty, "no ring survives")
  }

  private static func reducedMotionKeepsABriefStaticMarkAndDropsTheSecondRipple() {
    let feedback = MirrorTouchFeedback(animationsEnabled: false)
    check(feedback.rippleLength < MirrorTouchFeedback().rippleLength, "a shorter static ripple")
    check(feedback.holdFade == 0, "the ring goes without a fade")

    feedback.secondaryTap(at: at(1, 1), now: 0)
    check(feedback.ripples.count == 1, "one circle, not two")
    feedback.tick(now: feedback.rippleLength)
    check(!feedback.isActive, "the static mark is brief")

    // A released ring goes without a fade window.
    feedback.beginHold(at: at(2, 2), now: 10)
    feedback.endHold(now: 20)
    feedback.tick(now: 20)
    check(!feedback.isActive, "the ring is gone at release")
  }
}
