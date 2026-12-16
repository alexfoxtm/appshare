import Foundation

/// Offline probe for MirrorPictureSuspension. It opens nothing:
///   swiftc apps/mobile/modules/appshare-mirror/ios/MirrorPictureSuspension.swift \
///     apps/mobile/modules/appshare-mirror/tests/MirrorPictureSuspensionProbe.swift -o /tmp/picture-suspension && /tmp/picture-suspension
///
/// What only a device can prove (UIKit delivery of screenshot vs
/// background/lock, that the armed expiry closes the exact picture, and that a
/// resumed keyframe actually redraws) is documented here: the surface captures
/// the exact owner/grant when the loss starts and revalidates both before it
/// resumes or ends anything, the same check as every other path, so the Duo
/// must show the live stream resuming after a screenshot with no reconnect.
@main
struct MirrorPictureSuspensionProbe {
  static var assertions = 0

  static func check(_ condition: Bool, _ label: String) {
    assertions += 1
    precondition(condition, label)
  }

  static func main() {
    check(MirrorPictureSuspension.bound == 120, "bound is the shared 120 s")

    // Fresh suspension resumes trivially.
    var fresh = MirrorPictureSuspension()
    check(!fresh.isSuspended, "fresh is not suspended")
    check(fresh.resume(now: 100) == .resumed, "fresh resume is a no-op resume")
    check(fresh.remaining(now: 100) == 0, "fresh remaining is zero")
    check(!fresh.expired(now: 100), "fresh never expired")
    check(!fresh.expired(now: 10_000), "fresh never expires")

    // One suspension, then resume inside the bound.
    var held = MirrorPictureSuspension()
    check(held.suspend(now: 1_000), "first suspend starts")
    check(held.isSuspended, "suspended after first suspend")
    check(!held.suspend(now: 1_001), "repeat never extends the bound")
    check(held.remaining(now: 1_010) == 110, "remaining counts down from the first suspend")
    check(!held.expired(now: 1_000 + 119), "just inside the bound is not expired")
    check(held.resume(now: 1_010) == .resumed, "resume inside the bound resumes")
    check(!held.isSuspended, "resume clears the suspension")

    // Expiry ends instead of resuming.
    var stale = MirrorPictureSuspension()
    check(stale.suspend(now: 2_000), "stale suspend starts")
    check(stale.expired(now: 2_000 + 120), "exactly the bound is expired")
    check(stale.expired(now: 2_000 + 10_000), "past the bound stays expired")
    check(stale.resume(now: 2_000 + 121) == .expired, "resume past the bound expires")
    check(!stale.isSuspended, "expiry clears the active suspension")
    // main: the expired loss is over, so its bound keeps reading as expired.
    check(stale.expired(now: 2_000 + 200), "an expired loss stays expired")
    // failure: a later event must not turn it into a resume or a fresh bound.
    check(stale.resume(now: 2_000 + 200) == .expired, "resume after expiry stays expired")
    check(!stale.suspend(now: 2_000 + 300), "a repeat after expiry starts nothing")

    // The armed expiry fires once, exactly at the bound.
    var expiring = MirrorPictureSuspension()
    check(expiring.suspend(now: 6_000), "expiry suspend starts")
    check(!expiring.expire(now: 6_000 + 119), "before the bound nothing expires")
    check(expiring.isSuspended && !expiring.isEnded, "a refused expiry changes nothing")
    check(!expiring.suspend(now: 6_010), "a repeat never restarts the bound")
    check(expiring.expire(now: 6_000 + 120), "the bound expires the loss")
    check(expiring.isEnded && !expiring.isSuspended, "expiry ends the loss")
    // failure: the one deadline never fires twice, extends, or resumes.
    check(!expiring.expire(now: 6_000 + 121), "a fired expiry never fires again")
    check(expiring.resume(now: 6_000 + 130) == .expired, "resume after the fired expiry stays expired")
    check(!expiring.suspend(now: 6_200), "no new bound is started before a clear")

    // Clear drops the suspension without deciding.
    var cleared = MirrorPictureSuspension()
    check(cleared.suspend(now: 3_000), "clear-case suspend starts")
    cleared.clear()
    check(!cleared.isSuspended, "clear drops the suspension")
    check(cleared.resume(now: 3_000 + 10_000) == .resumed, "resume after clear is a no-op")
    check(cleared.suspend(now: 3_000 + 400), "clear allows a new loss")

    // A new loss after a resume starts a fresh bound.
    var again = MirrorPictureSuspension()
    check(again.suspend(now: 4_000), "first loss starts")
    check(again.resume(now: 4_010) == .resumed, "first loss resumes")
    check(again.suspend(now: 5_000), "second loss starts fresh")
    check(again.remaining(now: 5_010) == 110, "second loss counts from its own start")
    check(again.resume(now: 5_010) == .resumed, "second loss resumes")

    print("PASS mirror picture suspension: repeat, resume, expire, frozen, clear (\(assertions) assertions)")
  }
}
