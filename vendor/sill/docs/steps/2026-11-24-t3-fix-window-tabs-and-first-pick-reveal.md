# Scoped window tabs and first-pick reveal

The Galaxy and iPad stream headers show tabs when the live paired grant lists at
least two windows and the strip has room for one 96 dp or pt tab. The title and
subtitle truncate at roughly 35% of the bar, capped at 220 dp or pt, when tabs
are visible. The full identity width is available when the strip is hidden.
Switch Window remains in the overflow menu.

The devices sort tabs by window ID and bring the active tab into view. Android
keeps the same button views while the window IDs are the same. Both devices
track the pending target until it becomes active, leaves the list, the scope
changes, the host reports failure, the view or session detaches, or the existing
20-second deadline expires. The Mac republishes the live catalog with the
existing one-shot failure flag when it declines a request under the current
scope. The negotiation, selection payload, and compatibility floor are defined
in [Compatibility](../COMPATIBILITY.md).

## Root cause of the 516 ms failure

### Observed

The host accepted the first selection at 14:30:27.655 and logged a failure at
14:30:28.171. It accepted the retry at 14:30:33.425 and granted it 1.761 s later,
after fitting the window and receiving the first frame. A later pick retired
that connection and logged that it restored Tailscale. The first failure and
retry logs do not identify the selected row kind or the failure stage. The
device's first failure note had rotated out. The retained host and system logs
contain no corresponding lookup timeout, Screen Recording verdict, exact
`Choose App: picker <reason>` rejection, fit, capture, or restore line for the
failed attempt.

The activation wait with only `hasWindow` evidence and an injected clock takes
750 ms. That exit cannot account for 516 ms on a fresh ticket. It could fit the
earlier failures at about 1.45–1.6 s. A full reopen wait or the reveal cutoff
also takes longer than 516 ms.

### Inferred

At `be389844`, a bounds mismatch could silently abort the grant's
`controlCurrent` check after the approximately 80 ms AX sample pause and
150 ms focus pause. With dispatch and catalog work, the estimated 400–550 ms
makes this the best timing fit. A stale exact-window pick or transient empty
or failed ScreenCaptureKit catalog could also produce the observed log. An
activation-policy flip fits only with an additional stall. A failed minimized
window restore or a capture probe superseded before its verdict are less likely
possibilities. The log cannot distinguish these exits.

## Reveal on the original ticket

The catalog uses the regular-app and current scoped-owner listing rules from
`be389844`. An app disclosed while regular remains eligible at selection if its
bundle and process launch still match. The host classifies the picked app once
for reveal using its accessory activation policy or a truthy `LSUIElement`.
The installed Tailscale Info.plist reports `LSUIElement = true`. The review's
read-only sample observed the running app with a regular activation policy.

Reopen reserves time for the status-menu read when both observations fit.
With 1.30–1.44 s left, reopen still gets a catalog inspection. If the status menu
cannot be dispatched, polling can continue to the original cutoff. The first
pick leaves 11.5 s for grant and capture, and a handoff leaves 12.5 s. Ordinary
exact-window selections use their existing lookup without a reveal budget.

A same-process AX standard window establishes an open document, including one
that is minimized or on another Space. The host checks this during the initial
inspection and again when dispatching a reveal action. Menu-bar chrome and an
ordered-out WindowServer surface do not by themselves establish a document.
If AX is incomplete and WindowServer cannot rule out an open window, an ordinary
app skips reopen. The agent rule allows reopen for a retained surface with no
visible window. A real off-screen agent document hidden from AX remains ambiguous.

After reveal, an exact window pick can recover one newly visible window with
the same title. A running-app pick can accept one newly visible window with any
title. If a grant loses a revealed candidate, recovery checks capture access
and resolves the original choice again. If the grant instead aborts because the
window moved or resized, the host can retry once within the same ticket, after
a fresh proof of the same window ID, owner, launch, bundle, title and visibility.
Finder, TextEdit, Activity Monitor and the iTerm2 fit hold retain their separate
paths.

Choose App's selection and window-switch failure logs append a host-only stage
to the existing device note. A lock or supersession can leave the denial note
absent. If the denial still reaches the viewer, iPad's selection uses “The Mac
couldn’t share that window.” Galaxy shows “The Mac didn’t provide its app list.
Try again.”

## Verification

The baseline replay compiled unchanged Swift policy sources from `f04b72ac`,
and exercised the old iPad clear predicate verbatim. It exited 1 with these
regressions.

```text
FAIL reopen inspection with 1.3 seconds left
FAIL reopen inspection with 1.35 seconds left
FAIL reopen inspection with 1.44 seconds left
FAIL exact picks refuse differently titled replacements
FAIL tabs stay in ascending id order
FAIL tab label strips controls and respects the title cap
FAIL pending target clears when removed
FAIL pending target clears when active
FAIL the grant reports a bounds-specific abort for an exact retry
```

The last line is a source-wiring check. The current pure bounds policy exercises
same-window retry and rejects another ID, PID, launch, bundle or title, repeat
attempts and expired tickets. The scoped-tab checks exercise host reordering,
selection, title sanitization, visibility, and pending-target transitions.
A JVM replay with the original Kotlin tab model and pending predicate also
exited 1. The old model changed tab order after a host reorder and kept a
removed target pending when the scope and active ID stayed the same.

The budgeted `resolve` tests cover a retryable lookup that proceeds to the
status command and a known window that skips the menu while reopen continues to
be observed. The agent versus ordinary-app test covers the dispatch decision
when AX cannot establish a document. These cases preserve existing behavior.


The current focused run passed 71 reveal, 10 scoped-tab and 49 scoped-switch
assertions. The window-picker check passed, and the catalog function body
matches `be389844` byte for byte.

- `Tests/checks/run-all.sh` passed all 101 checks in 723 s.
- `swift build -c release` succeeded.
- The Android Gradle build reported 154 protocol and 27 app tests with zero
  failures. The live-host probes returned early without a configured host.
  The fresh `vendor/sill-android/app/build/outputs/apk/debug/app-debug.apk`
  verified with APK Signature Scheme v2. SHA-256 is
  `d1c329fac0543c526e301a8d3ea812e58b17f7cf570514c8b76f7a9bc926605a`.
- `./scripts/build-ipad.sh simulator` produced an unsigned arm64 and x86_64
  bundle. The command used a task-local build directory, and its temporary
  path override was restored.

The build and check evidence covers synthetic fixtures. Live Tailscale reveal,
closed status-menu timing, and rendered window layouts and switches on the
Fold and iPad remain unverified.

## Round 2

After reopen or status-menu reveal, an app pick again takes the unique main-title
window or falls back to the first eligible window. Exact picks still require the
original ID and title, or a single newly visible replacement with the same title.
An empty follow-up keeps the earlier catalog note and stage. Reopen skips its
follow-up when less than one poll fits. The split iPad header gives the identity
its leading page width. Galaxy places the entire header in one fold pane, where
the identity and tabs still share a row.

The reveal check passed 75 cases. A baseline probe used `83bc3078`'s
`resolve` and extracted coordinator choice logic with synthetic windows.
It exited 1 on the multi-window app pick and all three failure-retention
cases. The scoped-tab (10), scoped-switch (49) and window-picker checks passed.
The Mac release build passed. The iPad simulator build passed and its executable
contains arm64 and x86_64 simulator slices. A temporary task-local output path
kept the iPad build isolated, and the script was restored afterward.

Rendered iPad layout and live reveal timing remain unverified. The handoff
`grantPicked` budget for a switching agent window remains a residual nit.
