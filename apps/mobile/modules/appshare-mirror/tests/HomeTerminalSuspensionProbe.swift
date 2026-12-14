import Foundation

// Offline synthetic vectors for the bounded foreground-loss decision. No view,
// ticket, socket, PTY or device is involved:
//   swiftc apps/mobile/modules/appshare-mirror/ios/HomeTerminalSuspension.swift \
//     apps/mobile/modules/appshare-mirror/tests/HomeTerminalSuspensionProbe.swift \
//     -o /tmp/HomeTerminalSuspensionProbe && /tmp/HomeTerminalSuspensionProbe
//
// What only a device can prove: that UIKit delivers inactive for the
// notification panel, the app switcher preview and the call banner while a
// real background, a lock and a scene disconnect still end the owner; that the
// opaque cover is what the app-switcher snapshot shows; that the keyboard and
// IME composition are gone during the suspension; and that the exact kept
// attachment resumes with focus only inside the bound.

@main
private struct HomeTerminalSuspensionProbe {
  static func main() {
    aRepeatNeverExtendsTheBound()
    resumeInsideTheBoundKeepsTheSameOwner()
    resumeAfterTheBoundExpires()
    aFrozenProcessCannotResumePastTheBound()
    aLockedDisplayIsNeverASuspension()
    aLaterSuspensionAfterResumeStartsFresh()
    clearEndsTheSuspensionWithoutRevivingIt()
    print(
      "PASS home terminal suspension: repeat, resume, expire, frozen, lock, fresh, clear"
    )
  }

  private static func aRepeatNeverExtendsTheBound() {
    var suspension = HomeTerminalSuspension()
    precondition(!suspension.isSuspended)
    precondition(suspension.suspend(now: 10))
    // A second blur/background callback keeps the first instant.
    precondition(!suspension.suspend(now: 900))
    precondition(suspension.remaining(now: 60) == 70)
    precondition(!suspension.expired(now: 60))
    // The repeat at 900 did not restart the clock: the first instant still expires it.
    precondition(suspension.resume(now: 130) == .expired)
  }

  private static func resumeInsideTheBoundKeepsTheSameOwner() {
    var suspension = HomeTerminalSuspension()
    precondition(suspension.suspend(now: 0))
    precondition(suspension.resume(now: 119.999) == .resumed)
    precondition(!suspension.isSuspended)
  }

  private static func resumeAfterTheBoundExpires() {
    var suspension = HomeTerminalSuspension()
    precondition(suspension.suspend(now: 0))
    // Exactly at the bound is already expired, never one more tick.
    precondition(suspension.resume(now: HomeTerminalSuspension.bound) == .expired)
    precondition(!suspension.isSuspended)
  }

  private static func aFrozenProcessCannotResumePastTheBound() {
    // The expiry callback may never run while the process is frozen: resume is
    // the second fence and must still refuse to revive the owner.
    var suspension = HomeTerminalSuspension()
    precondition(suspension.suspend(now: 0))
    precondition(suspension.expired(now: 10_000))
    precondition(suspension.remaining(now: 10_000) == 0)
    precondition(suspension.resume(now: 10_000) == .expired)
  }

  private static func aLockedDisplayIsNeverASuspension() {
    precondition(HomeTerminalSuspension.isLocked(protectedDataAvailable: false))
    precondition(!HomeTerminalSuspension.isLocked(protectedDataAvailable: true))
  }

  private static func aLaterSuspensionAfterResumeStartsFresh() {
    var suspension = HomeTerminalSuspension()
    precondition(suspension.suspend(now: 0))
    precondition(suspension.resume(now: 0.5) == .resumed)
    precondition(suspension.suspend(now: 2_000))
    precondition(suspension.resume(now: 2_050) == .resumed)
  }

  private static func clearEndsTheSuspensionWithoutRevivingIt() {
    var suspension = HomeTerminalSuspension()
    precondition(suspension.suspend(now: 0))
    suspension.clear()
    precondition(!suspension.isSuspended)
    precondition(!suspension.expired(now: 10_000))
  }
}
