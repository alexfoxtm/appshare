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
A verified attached sheet or dialog retains its parent for automatic follow.

An explicit selection, a visibility follow, or a close fallback makes a new scoped
publication on the same paired connection. The host verifies the candidate's
ID, process launch, title, visibility and live frame before retiring the old grant.
It restores the previous fit, clears field, divider, and scroll state, and builds
capture and Accessibility against the selected window. The previous window appears
among the siblings while it remains listable and on screen. Only a real window with
a verified empty Accessibility window list can use the no-match panel path. Input
on that path still requires the existing uncovered point, exact window, trusted
Accessibility, and verified hit checks. Switching does not activate the app or
raise its windows.

The selected window stays selected through a restack or reappearance of its immediate
predecessor. If the current window goes off screen, the host tries the most recent
still-visible window in the same app, or the frontmost eligible sibling if none
has streamed before. With no sibling or no valid fallback grant, sharing ends.
A stale selection refused before capture rebind leaves its original share in place.
If capture startup fails after retirement, the connection can return to a waiting
window list.

The viewer opts in with the version 1 hello. The live window list answers with a
new scope for every rebind. Both viewers send the existing kind 6 source plus
that scope from Switch Window in the session menu. Input and menu requests from a
previous scope are refused. The window list precedes the new parameter sets and
picture. The host preserves pointer, terminal, clipboard, mic and app-audio consent.
The earlier scoped sibling hello still uses the reconnect path, and Choose App
continues to select other apps with its existing behavior.

## Verification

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
