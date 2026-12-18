**Disable the pairing path toggle while a pairing is working (2026-12-18, branch `issue-194-pair-toggle` from main at 34bfd0b).**

Issue #194. In `PairingOverlay`, Enter Code Instead and Scan Code Instead stayed active while a
pairing was running. Tapping one set `client.pairing = .idle` without cancelling the dial, so the
overlay dropped "Pairing with…" and a second pairing could start over the first.

`PairingOverlay.linkActions` now applies `.disabled(working)` to the path toggle, matching
`AddMacCard.pathToggle`. Cancel stays a separate, enabled control and still calls
`client.cancelPairing()`. `working` is true only for `.working`, so after a failure or cancellation
the toggle is enabled again as before. `AddMacCard`, `ContentView` and `StreamClient+Remote.swift`
are untouched. No upstream port; `UPSTREAMS.md` needed no change.

## Verified

- `Tests/checks/pairing-overlay-toggle/run.sh`: 10 checks, 0 failed; removing `.disabled(working)`
  makes it fail.
- `Tests/checks/repo-rules/run.sh`: 11 of 11 rules hold.
- Repo rule source checks run from `vendor/sill`; no simulator and no Xcode app build.

## Untested

- On-device iPhone Duo touch, keyboard and VoiceOver activation while a pairing is running. The
  check reads the source and parses `PairingOverlay.swift`; it does not render the overlay.
