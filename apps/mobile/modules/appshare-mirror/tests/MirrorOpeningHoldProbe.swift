import Foundation

/// Offline probe for MirrorOpeningHold, the one-frame hold a replaced picture
/// leaves while the next display opens. It opens nothing:
///   swiftc apps/mobile/modules/appshare-mirror/ios/MirrorOpeningHold.swift \
///     apps/mobile/modules/appshare-mirror/tests/MirrorOpeningHoldProbe.swift -o /tmp/opening-hold && /tmp/opening-hold
///
/// What only a device can prove is what the layer shows: that the held frame is
/// the last drawn one, that the first new frame replaces it in one turn with no
/// blank, and that a real switch never lets a touch through. The policy here is
/// the decision half; the surface applies exactly these answers.
@main
struct MirrorOpeningHoldProbe {
  static var assertions = 0

  static func check(_ condition: Bool, _ label: String) {
    assertions += 1
    precondition(condition, label)
  }

  static func main() {
    // A hold is admitted only for a same-owner replacement with a frame on an
    // on-screen surface and the app in front.
    check(
      MirrorOpeningHold.admits(
        previousOwner: 7, nextOwner: 7, hasPicture: true, appActive: true, hosted: true),
      "same connection, frame, front and hosted admits")
    check(
      !MirrorOpeningHold.admits(
        previousOwner: nil, nextOwner: 7, hasPicture: true, appActive: true, hosted: true),
      "a first start has no picture to hold")
    check(
      !MirrorOpeningHold.admits(
        previousOwner: 8, nextOwner: 7, hasPicture: true, appActive: true, hosted: true),
      "another Mac's owner is never inherited")
    check(
      !MirrorOpeningHold.admits(
        previousOwner: 7, nextOwner: 7, hasPicture: false, appActive: true, hosted: true),
      "nothing to hold without a picture")
    check(
      !MirrorOpeningHold.admits(
        previousOwner: 7, nextOwner: 7, hasPicture: true, appActive: false, hosted: true),
      "a background app holds nothing")
    check(
      !MirrorOpeningHold.admits(
        previousOwner: 7, nextOwner: 7, hasPicture: true, appActive: true, hosted: false),
      "an unhosted surface holds nothing")

    // One hold at a time; a repeat never starts a second frame.
    var hold = MirrorOpeningHold()
    check(hold.begin(deadline: 60), "the first replacement holds")
    check(hold.isHolding, "holding after begin")
    check(!hold.begin(deadline: 60), "a repeat never starts a second hold")

    // Every way an opening ends releases the one held frame.
    func held() -> MirrorOpeningHold {
      var hold = MirrorOpeningHold()
      check(hold.begin(deadline: 60), "scenario hold starts")
      return hold
    }
    var ended = held()
    check(ended.release() == .release, "a mirror end releases")
    check(ended.release() == .idle, "a second release is a no-op")
    check(!ended.isHolding, "no hold after release")
    var drawn = held()
    check(drawn.drawn() == .release, "the new frame ends the hold")
    check(drawn.drawn() == .idle, "a second drawn is a no-op")
    // A release with no hold can never clear a live picture.
    var idle = MirrorOpeningHold()
    check(idle.release() == .idle, "release without a hold decides nothing")

    // A zero or negative deadline never holds, and a fresh hold works after one.
    var expired = MirrorOpeningHold()
    check(!expired.begin(deadline: 0), "a passed deadline holds nothing")
    check(!expired.begin(deadline: -5), "nor a negative one")
    check(expired.begin(deadline: 2), "a live deadline holds")

    print("PASS mirror opening hold: admit, one frame, release reasons (\(assertions) assertions)")
  }
}
