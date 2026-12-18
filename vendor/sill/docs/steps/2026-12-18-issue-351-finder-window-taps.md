**Share One Window: Finder taps and a pick that starts nothing (2026-12-18, branch
`issue-351-finder-window-taps` from `origin/mac/0.7.0`, issues #351 and #387, part of #337).**
A tap in a shared Finder window changed nothing, and a single-window pick on Mac 388 left the
iPad on "Waiting for the Mac to share…" with no line in the Mac log. This is the Mac host's half.
The pull request closes none of them: #337, #340, #351 and #147 stay open until device proof.

- `ScopedPopupClickPoster`: a native click is no longer an `NSEvent` posted to the app's process.
  Finder and TextEdit drop every event addressed to their process, even one carrying the window
  number and the window-relative point. The click now goes to the session tap at the verified
  screen point, with the shared window's fields, and the pointer is warped back when the click
  moved it and no button is down. Probed on this Mac against a disposable Finder folder and a
  TextEdit document: the PID event changed no selection and no insertion point; the session-tap
  click selected the Finder row, opened a text file on a double click, and moved TextEdit's
  insertion point.
- `startSingleWindow` returns a named failure (`notCurrent`, `busy`, `capture`, `lookup`,
  `proof`, `pipeline`, `approval`) instead of `false`. Its caller prints it and answers the device
  with the picker kept and a note, instead of resetting silently. `handleSingleWindowChoice`'s one
  guard is split so a refused exact choose says why in the log and, when the list is stale, on the
  device. `StreamServer` logs an exact choose it drops before the coordinator (no foreground, no
  selection, changed lock, not permitted), the layer that had no line at all on Mac 388.
- A transient exact-window miss now retries the same window inside `ExactWindowGrant.settleBudget`,
  as generation 1 does; ScreenCaptureKit's frame can lag the window server, and v2 refused the
  first stale look.
- Checks: `scoped-popup` (native click fields, pointer restore), `scoped-presence` (the kept
  connection and the named start failure), `window-picker`. `swift build --target SillHostCore`
  compiles. No device was driven and no Mac app was built or installed: the tap in a shared Finder
  window still needs a screenshot from a build that contains this.
