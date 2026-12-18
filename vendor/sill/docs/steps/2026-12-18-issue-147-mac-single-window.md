**The single-window capture stop (2026-12-18, branch `issue-147-mac-single-window` from
`origin/mac/0.7.0`, issue #147).** The issue was reopened as Mac host work after its fix had already
landed on `mac/0.7.0` in #150 (`cdcbc9c1`): a recoverable ScreenCaptureKit stop reserves a single
window's grant, retries the exact window, waits while it is off screen, and keeps the connection at
retry exhaustion. The source at the branch point already satisfies that retry contract.

- Closed the half the fix did not cover: when the exact window had moved, both the capture-loss
  handler and the pending-resume path in the watch called `resetViewerMode` without
  `keepingConnection`, and `stopScopedShare` cuts a single window's socket when the recipient is not
  kept. The frozen choice still ends on a move, but the device now stays connected, gets the note
  "The shared window moved. Choose the window again." and is offered the window again.
- Added the checks and mutants for both paths (`scoped-presence`: 196 checks, 31 of 31 mutants).
- Review round: a moved live window read as `SourceState.ended`, so a queued picture cancelled the
  dedicated session before the watch could retire it, and both watches and `rebindScopedBounds`
  still reset without keeping the connection. A moved live window now reads `waiting` (no picture,
  no cancel), and all three retire through `retireMovedSingleWindow`. A confirmed close keeps the
  `.windowClosed` path (`scoped-presence`: 199 checks, 33 of 33 mutants).
- `headless-window` still expected #150's old one-line rebind and failed on the base. Its ordered
  assertion now names the single-window guard between the frame compare and `applyPlacedFrame`
  (448 passed, 0 failed).
- The retry itself is #150's; this does not change when a move ends the choice, only that it no
  longer costs the device its connection.
