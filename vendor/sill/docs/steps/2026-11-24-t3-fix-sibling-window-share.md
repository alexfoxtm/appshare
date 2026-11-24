**Sibling-window sharing and handoff (2026-11-24, branch `t3/fix-sibling-window-share` from main at `f3778eef`).**

This follows the review of `d15d3fe2`. During a scoped share, the Mac samples the shared process's
live on-screen window order before a click. It compares both orders against the eligible IDs in
the next catalog. This avoids following a window just because the previous catalog had yet to list
it. For panel pointer clicks, a sibling already above the shared panel can qualify by gaining
verified Accessibility focus. A failed or ambiguous focus read supplies no evidence for this path.
The Mac verifies the exact source and checks the front window again before reserving the handoff.

A pending lookup or ready Choose App offer holds off auto-follow until its own deadline. An expired
chooser no longer holds the slot. The scoped accessory owner can offer its exact on-screen windows.
App-only and minimized entries require a regular app, as their reveal path does.

An iPad accepts `windowSwitch` with a pending explicit selection and `siblingFollow` without one.
It advertises sibling follow on paired connections. Galaxy treats a mismatched handoff as a closed
connection. The existing same-launch catalog filter and same-key, same-route handoff still apply.

The synthetic checks cover the chooser phases and deadlines, choice kinds, live click-time order,
same-order focus change, and the viewer's handoff intent. Live macOS focus behavior and physical
device acceptance remain to be checked.

## Verification

- `Tests/checks/run-all.sh` in `vendor/sill` passed 97 of 97 checks. The run ended with
  `Pure checks, 675 s in all:` and `All passed.`
- `swift build -c release` reported `Build complete! (56.83 sec)`.
- Gradle `:protocol:test` passed 150 tests and `:app:testDebugUnitTest` passed 27 tests.
- `./scripts/build-ipad.sh simulator` reported `** BUILD SUCCEEDED **`. The unsigned AppShare
  bundle contains arm64 and x86_64 simulator executables.
- The iPad build output and the iTerm fixture's socket were redirected into the assigned worktree
  for these runs. Both scripts were restored afterwards.
