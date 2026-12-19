**Share One Window says why the shared window's picture waits (2026-12-18, branch `issue-390-window-waiting-reason` from `origin/mac/0.7.0` at 7a30e5df, issue #390, part of #337).**

## What

When the window shared with Share One Window was minimized, moved to another Space or its app
hidden, the Mac kept the share, its grant and the connection but only logged
`share.windowWaiting`: the device got no frames and no reason, so it showed a frozen picture. This
is the Mac host's half; the device's display of the reason is #397.

- `SharedWindowWait` (`Sources/StreamProtocol/SharedWindowWait.swift`): kind 226, JSON
  `{"reason": "minimized" | "otherSpace" | "appHidden"}`, and a nil reason when the window is back.
  An older device maps the kind to `.unknown` and skips it, as it did before.
- `CatalogWindows.WaitReason` and `waitReason` (pure): a hidden app is `appHidden`; otherwise
  Accessibility's minimized answer for the exact window is `minimized`, else `otherSpace`.
  `WindowSizer.isMinimized` asks the AX window (the same match as `element(for:)`, 0.5 s timeout)
  and answers nil when Accessibility is off or the app does not answer, so the reason is never
  guessed.
- `ScopedWindowShare.windowWaitReason` and `reportedWindowWait`: one report per wait, shared by the
  liveness watch and the capture-loss path, so the device gets one message, not two.
- `StreamCoordinator.reportWindowWait` logs `share.windowWaiting reason=…` and sends the wait
  once; `reportWindowBack` logs `share.windowBack` and sends the return once. The share, its grant
  and the connection stay throughout, and a closed window still ends the share as today.
- `ScopedPublication.allowsWindowWait` and `StreamServer.sendSharedWindowWait`: kind 226 goes only
  to the exact recipient under its generation, unlocked, on a ready connection. It is allowed
  while the grant is reserved but suspended by a recoverable capture loss, and never after a
  revoke.

## Decisions

- The wait belongs to the grant, not to the live capture. A recoverable loss suspends delivery
  (`live = false`) exactly while the window is off screen, so a live-only gate would drop the very
  message that explains the freeze. Kind 226 carries no picture and changes no grant state.
- The reason asks Accessibility for the minimized attribute only when the app is visible; a hidden
  app is named `appHidden` without it. An unreadable window-server look keeps the old log line and
  sends nothing.
- `SharedWindowWait` is a payload type of its own in StreamProtocol, as `CaptureGeometry` is for
  kind 224; `StreamMessageKind` only gains the case.
- Nothing else changes on the wire: the waiting window still gets its granted list, and older
  clients ignore kind 226.

## Verified

- `swift build --target SillHostCore`: Build complete.
- `Tests/checks/run-all.sh protocol scoped-presence scoped-share pointer-control display-wake compatibility goodbye capture-geometry repo-rules`:
  all pass (protocol ALL PASS; scoped-presence 223 checks; scoped-share holds; pointer-control
  187 checks; display-wake 382 checks; compatibility 244; goodbye 53; capture-geometry 33;
  repo-rules 11 of 11).
- `Tests/checks/scoped-presence/run.sh --mutants`: 42 of 42 caught before the dedicated-link
  change; after it, each of the three new mutants (the wait's grant gate, the dedicated
  allowlist, the send's policy) was run on its own and caught. A full re-run exceeded its
  30-minute timeout at 26 of 44, all caught.

## Untested for Noah

- No real-device run: no Mac app was built, installed or driven for this. The log lines and the
  kind 226 message are proven by the build and the pure checks only.
- `WindowSizer.isMinimized` reads real Accessibility state, so no check exercises it; the
  SillHostCore build compiles it.
