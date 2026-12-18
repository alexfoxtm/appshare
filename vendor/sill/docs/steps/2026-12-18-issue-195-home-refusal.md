**Home card refusals fold to the row their words name (2026-12-18, branch `issue-195-home-refusal` from `issue-193-pair-link` at 021d408).**

Issue #195. On the iPhone Duo, a refused home-card pairing stayed on the card while its words told the person to tap the Mac's row, which the card hides. `StreamClient.proved` now routes home-card failures through `homeCardFailed`: a wrong code still stays on the card under the code field, while expired, closed, stopped, proof-failed and unanswered refusals clear `homeAsk` (withdrawing the shown code) and leave the problem's words as `client.status`. `ConnectScreen` already folds the home card when `homeAsk` becomes nil and the pairing failed, and its rows draw the status line above the Mac rows; its existing onChange of `client.status` announces the line to VoiceOver. Over a stream the overlay keeps its own words and is not folded. `PairingOverlay`, the Tailscale sheet and the revoked-device sentence are unchanged.

## Verified

- `Tests/checks/home-refusal/run.sh`: 21 of 21 rules hold.
- `Tests/checks/pair-link-failure/run.sh`: 7 of 7 rules hold.
- `Tests/checks/repo-rules/run.sh`: 11 of 11 rules hold.
- `swiftc -parse` on `iOSClient/StreamClient+Home.swift`.

## Untested

- On-device iPhone Duo run. No simulator was opened and no Xcode app build was started here.
