# Switch scoped windows on the current connection

The scope is one granted Mac process launch. The host lists windows that pass the
existing catalog filter and are on screen. ScreenCaptureKit supplies eligibility
and WindowServer supplies visibility and order. A new visible ID is consumed once,
even if ScreenCaptureKit temporarily omits it. An off-screen retained ID can qualify
when it reappears. Among several arrivals the first in WindowServer order wins.
Automatic follows defer to a pending Choose App request or offer. An explicit
sibling pick or close fallback can supersede an unused offer.
Restacking established windows alone leaves the picture in place. A recent viewer
click can still qualify a sibling through the existing order and Accessibility check.
Automatic follow is suspended during field input and while a verified attached
sheet or dialog is open. The host uses the shared window’s Accessibility
attributes and a bounded child read, including when the viewer has no task menu.

An explicit selection, a visibility follow, or a close fallback makes a new scoped
publication on the same paired connection. The host verifies the candidate's
ID, process launch, title, visibility and live frame, resolves terminal input, and
matches Accessibility before retiring the old grant. It restores the previous fit,
clears field, divider, and scroll state, and starts capture on the selected window. The previous window appears
among the siblings while it remains listable and on screen. Only a real window with
a verified empty Accessibility window list can use the no-match panel path. Input
on that path still requires the existing uncovered point, exact window, trusted
Accessibility, and verified hit checks. Switching does not activate the app or
raise its windows.

Restacking the previous window alone leaves the share in place. Once it leaves
the visible window order, observing it reopen can trigger a new follow. A click
can advance it even while visibility follow suppresses it.

A failed preflight leaves the original grant live. After retirement, a failed fit,
capture startup, or activation allows one rebind to the still-visible original
window under a fresh generation and the original ticket deadline. The failed
sibling remains seen until it leaves the visible order. Menu subscriptions follow
the connection, and a negotiated peer sees a short failure note.

If the shared window closes, including during refit, the host tries the most
recent visible sibling, or the frontmost eligible one. The same connection
returns to a waiting list if it has no valid fallback or rollback grant.

The viewer opts in with the version 1 hello. The live window list answers with a
new scope for every rebind. Both viewers send the existing kind 6 source plus
that scope from Switch Window in the session menu. Input and menu requests from a
previous scope are refused. The window list precedes the new parameter sets and
picture. A late hello refreshes the static picture and enables exact panel
routing when the shared app has a verified empty AX window list. The iPad accepts
the scope only over its paired connection. The Android session requests a
keyframe after a scope change and gates input until that keyframe. Replacement
grants recheck current microphone availability.
The earlier scoped sibling hello still uses the reconnect path, and Choose App
continues to select other apps with its existing behavior.

## Original commit verification

The new pure check uses synthetic identities, catalog snapshots and publications.
It covers visibility without Accessibility, retained IDs, eligibility, selection,
compatibility, and the publication fence. Physical-device switching and Mac window
behavior are outside this verification run.

- `Tests/checks/run-all.sh` passed 99 of 99 check folders. Its summary was
  `Pure checks, 689 s in all:` and `All passed.`
- The new `scoped-window-switch` check passed all 25 assertions. The existing
  `window-picker` check also verified superseding an unused offer and preserving
  the reservation of an accepted pick.
- `swift build -c release` reported `Build complete! (44.60 sec)`.
- `./scripts/build-ipad.sh simulator` reported `** BUILD SUCCEEDED **`.
  The unsigned simulator executable contains arm64 and x86_64 slices.
- From `vendor/sill-android`, `./gradlew --offline --no-daemon :protocol:test :app:testDebugUnitTest :app:assembleDebug`
  succeeded. Gradle reported 151 protocol cases and 27 app cases with zero failures.
  Two protocol probes returned early because no live host was configured.
  The signed debug APK at `app/build/outputs/apk/debug/app-debug.apk` passed
  `apksigner verify`. SHA-256 is
  `c3653108f3b5368d20a99833687a9ce6eba83f5bf81543ab06783878b2703c9f`.
- Build output and the iTerm fixture socket stayed inside this worktree.
  The two temporary path overrides were restored.

## Review-fix verification

- `Tests/checks/run-all.sh` passed all 99 check folders. Its summary was
  `Pure checks, 685 s in all:` and `All passed.`
- `scoped-window-switch` passed 37 assertions. The check exercises the visibility
  baseline, rollback eligibility, and paired picture scope. It also checks the
  coordinator’s retirement order, late-hello keyframe request, and menu
  subscription handling without launching a host.
- `scoped-task-ui` passed three scenarios, including a sheet in a capped child
  read and sheet detection with no live task surface.
- `swift build -c release` reported `Build complete! (45.10 sec)`.
- `./scripts/build-ipad.sh simulator` reported `** BUILD SUCCEEDED **` and
  produced an unsigned arm64 and x86_64 simulator bundle.
- `./gradlew --offline --no-daemon :protocol:test :app:testDebugUnitTest :app:assembleDebug`
  succeeded from `vendor/sill-android`. Reports contained 152 protocol cases and
  27 app cases with zero failures. Two live-host probes returned early by
  design. The same-source scope regression exercises the Session’s outbound
  keyframe request, window selection, and input before and after a keyframe.
  The APK at `app/build/outputs/apk/debug/app-debug.apk` has SHA-256
  `1d7111e34ee40be81b34f6644928c7f007a5262fb03f74962e285f3ac4175f15`.

Live AX and ScreenCaptureKit behavior, including Tailscale’s Devices and Settings
windows, and Galaxy and iPad switching remain hardware acceptance cases. Sheet
detection depends on the parent exposing a matchable AX window and sheet evidence.

## Rollback and kept-connection fixes

- Rollback re-proves the original window ID, PID, launch, listability, visibility
  and exact live bounds. It takes the current title from the proved capture
  snapshot. A new selection still has to match the title offered to the viewer.
- Ending the scoped publication fences microphone packets and playout. A retained
  socket keeps its microphone pairing through rollback, a return to the picker,
  and temporary microphone unavailability.
- After connecting to iTerm2’s local API, AppShare checks the scripting window
  IDs. A successful list that omits the target allows the switch with the
  existing pointer approval and keeps terminal input requested for the next
  switch. This case shows the ordinary control note without the keyboard
  unavailable signal.
- An unavailable binding leaves a live terminal grant in place during switch
  preflight. Automatic follow skips the sibling and leaves it in the switcher.
  A rollback restores the original window even if terminal input is unavailable
  and carries the keyboard unavailable note. If Secure Input prevents a reliable
  window-kind reply, the binding is unavailable. For a first pick requesting
  Automation permission, Secure Input still blocks the permission attempt.
- Preflight failures and withdrawn follows preserve the live note and pending
  iTerm restore. The iPad opts into the same keyboard unavailable signal as
  Galaxy. It clears the open-menu state on a generation change, including
  same-window rollback, and dismisses the UIKit menu on update or teardown.
- View Only sheet detection reads the selected CG window's current title or uses
  the existing unique-frame match. The iPad limits failure alerts to the active
  scene and dismisses its open Menus pull-down when the scope changes.

### Verification

- The scoped window switch check passed 44 assertions. Five targeted mutations
  restored the old decisions individually, and all five caused test failures.
- A standalone dry-sink check linked the real MicrophoneReceiver and exercised
  four transitions. It verified that a retired grant refuses kind 48 offers, a
  fresh grant admits them on the same paired socket without a trust-list change,
  and cutting the connection revokes pairing and refuses subsequent offers.
- `swift build -c release` reported `Build complete! (46.33 sec)`.
- `./scripts/build-ipad.sh simulator` reported `** BUILD SUCCEEDED **`. Its unsigned
  AppShare executable contains arm64 and x86_64. Android source was unchanged.
- `Tests/checks/run-all.sh` passed 99 of 99 check folders. Its summary was
  `Pure checks, 676 s in all:` and `All passed.` The iTerm input fixture and
  attached-sheet checks passed in that run.
- Build and fixture output stayed under the worktree. The temporary output-path
  overrides in the two runners were restored.

Live app and device acceptance remains unverified, including exact AX matching,
attached-sheet evidence, terminal session resolution and microphone playout.

### Terminal availability and menu rebind verification

- The iTerm input fixture passed 10 request and classification checks. It used
  synthetic AppleEvent descriptors and the existing local socket fixture.
- The scoped window switch fixture passed 49 checks, including grant retention,
  rollback when terminal input is unavailable, and capability-gated feedback.
  The committed microphone receiver fixture passed four dry-sink checks.
- `Tests/checks/run-all.sh` passed 100 of 100 check folders. It reported
  `Pure checks, 711 s in all:` and `All passed.`
- `swift build -c release` reported `Build complete! (48.42 sec)`.
  `./scripts/build-ipad.sh simulator` reported `** BUILD SUCCEEDED **` for an
  unsigned arm64 and x86_64 bundle. The build output went to the worktree.
- Live iTerm2 scripting replies and UIKit menu dismissal remain unverified.
