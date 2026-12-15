import Foundation

// Offline synthetic vectors for the bounded foreground-loss decision. No view,
// ticket, socket, PTY or device is involved:
//   swiftc apps/mobile/modules/appshare-mirror/ios/HomeTerminalWire.swift \
//     apps/mobile/modules/appshare-mirror/ios/HomeTerminalSuspension.swift \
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
    mainline()
    failure()
    print("PASS home terminal suspension: mainline keeps one bounded owner; failure never revives it")
  }

  /// The one mainline: an opened owner resumes inside the bound, a later
  /// episode is fresh, and clear ends an episode without reviving it.
  private static func mainline() {
    var resume = HomeTerminalSuspension()
    precondition(!resume.isSuspended)
    precondition(resume.suspend(now: 0))
    precondition(resume.resume(now: 119.999) == .resumed)
    precondition(!resume.isSuspended)

    var fresh = HomeTerminalSuspension()
    precondition(fresh.suspend(now: 0))
    precondition(fresh.resume(now: 0.5) == .resumed)
    precondition(fresh.suspend(now: 2_000))
    precondition(fresh.resume(now: 2_050) == .resumed)

    var cleared = HomeTerminalSuspension()
    precondition(cleared.suspend(now: 0))
    cleared.clear()
    precondition(!cleared.isSuspended)
    precondition(!cleared.expired(now: 10_000))

    // One toolbar input episode: both the suspend and the resume are a new
    // generation, and only the active exact generation authorizes input.
    var fence = HomeTerminalInputFence()
    let first = fence.snapshot()
    precondition(first.generation == HomeTerminalInputFence.initialGeneration && first.active)
    precondition(fence.allowsToolbar(first.generation))
    let suspended = fence.setActive(false)
    precondition(!suspended.active && suspended.generation == first.generation + 1)
    let resumed = fence.setActive(true)
    precondition(resumed.active && resumed.generation == suspended.generation + 1)
    precondition(fence.allowsToolbar(resumed.generation))
  }

  /// The one failure case: a repeat never extends the bound, the bound is
  /// exact, and a frozen process or a locked display never revives the owner.
  private static func failure() {
    // A second blur/background callback keeps the first instant.
    var repeated = HomeTerminalSuspension()
    precondition(repeated.suspend(now: 10))
    precondition(!repeated.suspend(now: 900))
    precondition(repeated.remaining(now: 60) == 70)
    precondition(!repeated.expired(now: 60))
    // The repeat at 900 did not restart the clock: the first instant still expires it.
    precondition(repeated.resume(now: 130) == .expired)

    // Exactly at the bound is already expired, never one more tick.
    var exact = HomeTerminalSuspension()
    precondition(exact.suspend(now: 0))
    precondition(exact.resume(now: HomeTerminalSuspension.bound) == .expired)
    precondition(!exact.isSuspended)

    // The expiry callback may never run while the process is frozen: resume is
    // the second fence and must still refuse to revive the owner.
    var frozen = HomeTerminalSuspension()
    precondition(frozen.suspend(now: 0))
    precondition(frozen.expired(now: 10_000))
    precondition(frozen.remaining(now: 10_000) == 0)
    precondition(frozen.resume(now: 10_000) == .expired)

    // A locked display is never a suspension.
    precondition(HomeTerminalSuspension.isLocked(protectedDataAvailable: false))
    precondition(!HomeTerminalSuspension.isLocked(protectedDataAvailable: true))

    // A delayed call from before an interruption never authorizes input after
    // it, a repeat is not a new episode, and a suspended one authorizes none.
    var legacy = HomeTerminalInputFence()
    let stale = legacy.snapshot()
    precondition(legacy.allowsToolbar(nil))
    _ = legacy.setActive(false)
    _ = legacy.setActive(true)
    precondition(!legacy.allowsToolbar(stale.generation))
    precondition(!legacy.allowsToolbar(nil))
    let stable = legacy.snapshot()
    _ = legacy.setActive(true)
    precondition(legacy.snapshot() == stable)
    _ = legacy.setActive(false)
    precondition(!legacy.allows(legacy.snapshot().generation))
  }
}
