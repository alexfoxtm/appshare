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

## Follow-up on 3508a670

A trusted read with a known different frontmost PID now records `.notFrontmost` for the
shared process. An unknown frontmost app, an untrusted or failed AX read, and a foreground
change detected across the read still yield unknown focus. Only AX `.noValue` verifies that
the frontmost process has no focused window. `isFocused` still requires an exact AX element
match. The handoff checks the sibling's live ID, PID, title and bounds before using its focus
and repeats the checks when reserving the handoff.

A click on a non-key panel can activate its app and restore focus to an already-front sibling.
The panel input gate can accept that click because it checks the scoped target and uncovered
point and allows eligible panels in background apps. Both that sequence and a click that
deliberately focuses the sibling can produce the same evidence: a verified background app
before, the same eligible window order, and exact sibling focus after. Either sequence can
therefore cause a follow. The candidate remains limited to the eligible windows of the same
app launch. Choose App can return to the panel.

For a regular left click, the host records the live order after its input adapter attempts to
raise the shared window and before it dispatches the click. When a local raise had already put
the sibling first, the post-raise baseline can still detect the click putting it back first.

The catalog check covers focus before and after the click and both orders around a host raise.
An offline fixture compiled the focus reader and click dispatch paths from both revisions
against stubbed foreground, AX and order reads. On `3508a670`, the background-panel follow and
the regular post-raise follow failed, and an unsupported AX attribute incorrectly counted as
a known focus baseline. All six cases passed on the follow-up. The fixture used no live AX or
pointer input.

- `Tests/checks/run-all.sh` passed 97 of 97 checks. It ended with `Pure checks, 667 s in all:`
  and `All passed.` The catalog check passed all 130 cases.
- `swift build -c release` reported `Build complete! (44.71 sec)`.
- The iTerm fixture used a worktree-local socket for this run. Its runner was restored.
