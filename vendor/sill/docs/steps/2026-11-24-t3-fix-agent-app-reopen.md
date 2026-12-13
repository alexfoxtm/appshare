# Reveal a windowless menu bar app from Choose App

A regular, running Tailscale instance can close its main window while WindowServer keeps the
surface and its CGWindowID. The same thing can happen with other AppKit or SwiftUI apps. An
explicit app pick tries the running instance’s LaunchServices reopen first. A window that was
off screen can then qualify under the same ID as soon as it is on screen. The baseline contains
only pre-existing on-screen listable IDs and stays fixed through both attempts. A surface that
appears off screen during reopen can still qualify if it comes on screen during the fallback.

If reopen is declined, the resolver skips its wait. If reopen produces no window, the host reads
the app’s closed Accessibility status menus. It presses a unique enabled, unmarked, childless
Open or Show command for the exact localized app name, that name plus Window, or Main Window.
The title must match in full after case and whitespace normalization. The press requires an
explicit current app pick, the same owner and launch, an unlocked Mac, capture access, existing
Accessibility trust, and secure input off. The host rechecks eligibility and command ownership
before the press. Finder and TextEdit keep their dedicated actions and picker messages.

A successful empty AXWindows read plus an on-screen WindowServer snapshot with no listable
window establishes that the status command may be used. Catalog filtering ignores helper
surfaces such as LayerProbeParent. WindowServer titles can outlive an ordered-out window.
Minimized windows and windows on other Spaces count as open when Accessibility still lists
them. A verified minimized choice uses the existing exact unminimize path. For reopen, a
plausible off-screen catalog window and an incomplete AX read remain ambiguous.

## Timing

- The generic app path allows up to 1.5 s for the initial snapshot and 1 s to observe the existing
  activation. It polls for up to 1.5 s after a dispatched reopen, spends up to 1 s on the status
  menu, and polls for up to 1.5 s after the press. It returns on the first qualifying snapshot.
- The original 20 s host ticket gives the reveal 8.5 s on a first pick and 7.5 s on a switch. The
  elapsed time includes preceding grant serialization, capture requalification and the switch’s
  iTerm2 restore. Polls use the remaining budget. An iTerm2 restore already dispatched can finish
  accounting for its geometry, but the pick cannot continue past the reveal cutoff.
- For a switch, the broker carries the selected window into the same-key, same-route handoff.
  The exact grant still looks up and proves the chosen ID, title, owner, launch, visibility, and
  current bounds. This replaces the separate picker lookup after reconnect. The original expiry
  follows the handoff.
- The bounded stages after reveal total up to 10 s in either case (3 s requalification, 3 s grant
  lookup, 2 s settle and 2 s capture startup through the first sample). The corresponding totals
  are 18.5 s on a first pick and 17.5 s before reconnect and startup preparation on a switch.
  The remaining 1.5 s and 2.5 s cover preparation and delivery, including reconnect on a switch.
  Publication still requires a live ticket. A stalled reconnect, slow system call or optional
  control setup can exhaust the remaining budget and cause a denial.

## Verification

- `Tests/checks/run-all.sh` passed all 98 checks and printed `Pure checks, 681 s in all:`
  and `All passed.` The focused agent-app-reveal check was also rerun against the final fixture.
- `swift build -c release` printed `Build complete! (35.41 sec)`.
- The agent-app-reveal check has 52 cases, including 17 additions. They cover retained IDs,
  a late off-screen surface, helper exclusion, the declined reopen, zero polls after exit,
  the cumulative cutoff, early success and strict title matching. All six title assertions also
  pass against the original matcher. The focused check caught all five reintroduced regressions.
- The window-picker check covers the preserved expiry and exact window held through reconnect.
- Validation uses disposable fixtures and builds. Live Tailscale closed-menu availability
  and pick-to-stream timing on a physical device are still unverified.
