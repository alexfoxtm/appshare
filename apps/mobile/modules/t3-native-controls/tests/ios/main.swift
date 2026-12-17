// Host probe for MirrorRestoreRetry, the pure part of the bounded orientation
// restore in T3MirrorOrientationView. Run with tests/run.sh.
//
// A physical device is still required for everything UIKit owns:
// - A foldable Duo (or a hinge-capable iPhone) that rotates the window while
//   Mirror/HomeTerminal is focused, then leaves the route mid-rotation: the
//   window must return to portrait within the three attempts.
// - A pop/dismiss animation on iPhone: the first geometry request may be
//   declined while the transition animates; a retry must land it.
// - Backgrounding during a restore, then reactivating: scene activation must
//   reconcile and finish the restore from a fresh budget.
// - A plain iPhone outside the owner routes: no rotation at all, before and
//   after the restore.
// - iPad: unchanged, still .all (or portrait when the plist is portrait-only).
// The simulator cannot produce a hinge-capable window, and XCTest is not part
// of this module, so the UIKit half has no automated harness here.

import Foundation

var failures = 0

func check(_ passed: Bool, _ message: @autoclosure () -> String) {
  guard !passed else { return }
  failures += 1
  FileHandle.standardError.write(Data(("FAIL: " + message() + "\n").utf8))
}

func expect(_ retry: MirrorRestoreRetry, restoring: Bool, attempts: Int, _ label: String) {
  check(retry.isRestoring == restoring, "\(label): isRestoring \(retry.isRestoring), want \(restoring)")
  check(retry.attempts == attempts, "\(label): attempts \(retry.attempts), want \(attempts)")
}

check(MirrorRestoreRetry.interval > 0 && MirrorRestoreRetry.interval <= 1,
      "retry interval must be short, got \(MirrorRestoreRetry.interval)")
check(MirrorRestoreRetry.attemptLimit >= 1, "attempt limit must allow at least one request")

// Idle: no restore is owed, so no request may run.
var retry = MirrorRestoreRetry()
expect(retry, restoring: false, attempts: 0, "idle")
check(!retry.canAttempt, "idle must not attempt")
check(!retry.attempt(), "idle attempt must be refused")

// A release opens exactly attemptLimit requests.
retry.begin()
expect(retry, restoring: true, attempts: 0, "begin")
for n in 1...MirrorRestoreRetry.attemptLimit {
  check(retry.canAttempt, "attempt \(n) must be allowed")
  check(retry.attempt(), "attempt \(n) must be consumed")
  check(retry.attempts == n, "attempt \(n) must count")
}
check(!retry.canAttempt, "the limit is spent")
check(!retry.attempt(), "an attempt past the limit must be refused")
expect(retry, restoring: true, attempts: MirrorRestoreRetry.attemptLimit, "spent")

// A restored/allowed orientation ends the cycle and refunds the budget.
retry.finish()
expect(retry, restoring: false, attempts: 0, "finish")
check(!retry.canAttempt, "finished must not attempt")
retry.activated()
check(!retry.canAttempt, "activation must not revive a finished cycle")

// Re-entering after a spent limit starts a fresh cycle.
retry.begin()
expect(retry, restoring: true, attempts: 0, "begin after finish")
check(retry.attempt(), "a new release must attempt again")

// A new release restarts a cycle that is still in flight.
var restarted = MirrorRestoreRetry()
restarted.begin()
_ = restarted.attempt()
_ = restarted.attempt()
restarted.begin()
expect(restarted, restoring: true, attempts: 0, "released again")

// Scene activation reconciles a stuck cycle from a fresh budget.
var stuck = MirrorRestoreRetry()
stuck.begin()
for _ in 0..<MirrorRestoreRetry.attemptLimit { _ = stuck.attempt() }
check(!stuck.canAttempt, "stuck cycle must be spent")
stuck.activated()
check(stuck.canAttempt, "activation must reopen the budget")
check(stuck.attempts == 0, "activation alone must not count as a request")

// The retry loop the view walks: request, decline, retry, retry, stop.
var view = MirrorRestoreRetry()
view.begin()
var requests = 0
while view.canAttempt {
  _ = view.attempt()
  requests += 1
}
check(requests == MirrorRestoreRetry.attemptLimit,
      "view made \(requests) requests, want \(MirrorRestoreRetry.attemptLimit)")

if failures > 0 {
  FileHandle.standardError.write(Data(("\(failures) probe check(s) failed\n").utf8))
  exit(1)
}
print("MirrorRestoreRetry probe passed")
