# A tablet-class device gets a desktop layout (2026-11-23, branch `t3/scoped-window-min-width-fit` from main at 7a997e2)

A scoped share was fitting the Mac window to the device's usable area in points. An iPad 13" at 1376×944 looked right. A Galaxy Fold inner screen at 752×718 was narrow enough that a responsive window (a web view, Electron, Chrome, an adaptive AppKit app) dropped to its compact layout. The board looked cramped.

The host now asks for a wider window when that area is tablet-class, at the same aspect, then shrinks the result into the display's visible frame. The device already draws the frame aspect-fit and maps touches as fractions of the video frame, so the picture still fills the screen and a touch still lands on the same place in the window. No wire change. Existing device builds pick this up from the host. The behaviour change is the host's alone (`docs/COMPATIBILITY.md`).

## The floor

`ScopedWindowFit.minimumLayoutWidth` is 1024 points. `ScopedWindowFit.tabletMinimumWidth` is 600 points.

The floor applies when desktop layout is on, the share has no resolved terminal session, and the device's area is at least 600 points wide and under 1024. 1024 clears the common CSS layout breakpoints at 768 and 1024. The window frame is the layout width in Mac points, which a web view and AppKit treat as CSS pixels, and `min-width: 1024px` matches at 1024. 768 alone still leaves the compact layout many apps keep until 1024, and the Fold at 752 falls through both. An area already that wide, such as the iPad at 1376, is left as it is.

A narrower area stays 1:1. A folded Fold cover is about 360×736 and a portrait phone about 390×844. Widening those only shrinks the text, and the app stays on its compact layout. 599 stays 1:1. 600 takes the floor. Those areas, a resolved terminal session, and desktop layout off skip the floor. The display cap still applies to them. A client gets any of this only by sending the existing `fitSharedWindow` request.

A wider floor (Bootstrap's 1200, Tailwind's 1280) makes the Fold's nearly square area taller than many laptop visible frames. The display cap then shrinks it back under 1024, so the extra width never arrives. 1024 is the widest floor that a Fold-shaped area can still hold on a display about 980 points tall.

On a visible frame about 944 points tall the Fold lands near 988×944, under 1024. That is the display cap. It is accepted. There is no second floor at 960.

## The Mac's switch

Settings › Streaming › “Desktop layout on compact devices” (`HostConfig.desktopLayout`). On in the CLI and in Sill.app unless the Mac's user turns it off. Off is today's 1:1 fit. A device cannot change it. The switch does not refit a live share and does not restart the pipeline. `setTarget` writes it onto the running config at once, including when a bitrate change is waiting beside it, so nothing about the switch stays pending. `fitScopedWindow` reads that config when it fits.

The setting takes effect at the next fit. That is the next share, or the next viewport change, such as a fold, an unfold or a rotation. The caption under the switch says so.

A live refit was tried and dropped. Pausing, resuming, rebinding and a grant in progress all had to carry an owed fit, and those paths raced: a foreground during a window rebind never consumed it, a size-changing rebind could start capture while the viewer was paused, a viewport between foreground and the queued resume fitted and started twice, a foreground then an immediate background discarded the owed fit, and a toggle combined with a bitrate change stayed pending on a live share. A quiet config that arrived during a grant was also drained only when that grant had a fit element. Reading the switch at the next fit removes that surface. Pause, resume, rebind, the grant's completion and `applyPending` are the paths from main, plus the floor's size.

## Where the size is computed

`ScopedWindowFit.size` is the one size. `StreamCoordinator.fitScopedWindow` uses it for the Accessibility ask, the comparison with the live window, the log line's "asked", and the restore record (`fits.fitted(..., asked:)`). The iTerm style settle uses that same target.

The comparison is `WindowRestore.same`, two points on either axis, the same rule as on main. A window that is already 1022 or 1023 wide when the target is 1024 stays as it is. That miss of one or two points is accepted. The host does not write it, so the borrowed iTerm settle is never asked for a move inside that tolerance. `settledITermFit` is the function from main.

The log line names the scale, for example `Fitted the shared window to 1024×977 pt (asked 1024×977 for a 752×718 area, desktop layout ×1.36)`. A Fold capped at 988×944 logs ×1.31. Desktop layout off is named as such. The line is printed for a real fit, one that moved by more than two points, and it closes its parenthesis.

The stored viewport stays the area the device sent. The log's "for a Y area" is still that area. "Asked" is the scaled size.

`ViewportBounds.sharedWindowSize` stays the old 1:1 size. The shrink into the visible frame lives in `ViewportBounds.fitting`, and the widened size goes through it. A size that already fits is that size in whole points.

A resolved terminal session skips the floor, including when the on-screen keyboard sends a shorter area. The flag is `ScopedShare.terminalSession`, which is `terminal != nil`, read at each fit. A share that asked for terminal input and whose session did not resolve is pointer control and takes the floor. `terminalRequested` stays for the setup note and for `terminalInput` 0. Losing the session mid-share does not refit on its own. The window keeps its size until the next fit, a viewport change or the next share, and that fit reads whether a session is resolved then. There is no one-shot callback for the session appearing or dropping.

## Refit and restore

A later viewport with the same width and height does not enter the refit. The size compared with the live bounds is the scaled size, so a window that already has it, or is within two points of it, is not written again, and capture is not restarted for an unchanged read-back.

Restore is main's `WindowRestore`, unchanged. An earlier round kept the size last asked in `updateSettled` so a write landing after Stop still went home, but that also made Stop undo a person's resize made during a disconnected hold (asked 1024×768, settled 1000×768, resized to 1023×768 by hand, then Stop or hold expiry restored the original). That change is reverted: a write that lands after Stop can leave the window at the fitted size, as it could on main before this branch. A deliberate ask of one or two points is not issued.

When the display cannot hold the widened size, the result is the largest same-aspect size that does, and that can land under 1024. On a visible frame of 1512×944 the Fold lands at 988×944. A portrait phone on that frame stays 390×844. A cover stays 360×736. Folding and unfolding is two viewports: the cover is 1:1, the inner screen takes the floor.

## Capture

`CaptureScale` and the bitrate knob are unchanged. At 2× the Fold's 1024×977 is 2048×1954 pixels (4,001,792). The fitted iPad at 1376×944 and 2× is 2752×1888 (5,195,776), which the knob already serves. The display cap keeps the window inside the visible frame, so the capture is never larger than capturing that frame.

## Follow-ups

Not in this change:

- Honour `Viewport.scale` from the device, for a device-side “Larger text” setting.
- On-device Fold qualification: first tap, popup and caret in Favro, Claude, Chrome, and an AppKit app.
- Text quality at the larger capture on a 5G bitrate.

## Verified

Headless only. No hardware encoder, no real window, no device.

- `swift build -c release` completed.
- `settledITermFit` is byte-identical to main `7a997e2b`. `fitScopedWindow` still writes only when `WindowRestore.same` says the live size and the target differ. The size it asks is `ScopedWindowFit.size`. The log is `ScopedWindowFit.note`. `WindowRestore.swift` is main's, byte for byte. `fitScopedWindow` reads the desktop-layout switch once, for the size and the log line.
- `Tests/checks/scoped-window-fit`: 32 checks, 0 failed (Fold scaled, iPad unchanged, phone and cover left at 1:1, the 599/600 band, fold then cover then fold, desktop layout off, terminal exemption, the scale line and its closing parenthesis, 20,000 random areas). Its mutants: 11 of 11 caught.
- `Tests/checks/viewport-bounds`: 95 checks, 0 failed.
- `Tests/checks/window-restore`: main's check, unchanged.
- `Tests/checks/capture-scale`: 175 checks, 0 failed.
- `Tests/checks/away-quality`: passed, including the desktop-layout switch.
- `Tests/checks/repo-rules`: 10 of 11. The failure is `scoped-capture` with no README, already on this branch at c6011fc9. This change does not touch that check.

## Untested on a device

- A visible frame about 944 points tall cannot give the Fold a 1024-wide window. It lands near 988×944, which clears 768 and misses 1024. Accepted. No 960 special case.
- With overlay scrollbars off, a classic scrollbar can put the CSS viewport a few points under 1024.
- An app's own minimum or maximum size can still clamp what was asked. The share binds to the read-back, as before.
- Touches were checked by reading the iOS client (`HEVCDisplayView.videoRect`, `InputOverlay.normalized`) and the Android client (the letterboxed picture). They were not tapped on a device.
- The new pixel size was not sent through the hardware encoder.
