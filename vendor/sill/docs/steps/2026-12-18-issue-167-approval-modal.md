**Approve sudo keeps VoiceOver inside during a session (2026-12-18, branch `issue-167-approval-modal` from `issue-168-approval-fold` at 864f4bc).**

Issue #167. Over a session on the iPhone Duo, the Approve sudo overlay let VoiceOver move into the stream underneath. `StreamScreen`'s approval overlay now matches `PairingOverlay`: it is one VoiceOver modal container with `.accessibilityElement(children: .contain)` and `.accessibilityAddTraits(.isModal)`, and the session and stream are hidden from VoiceOver while it covers them. The VoiceOver escape gesture and hardware Esc both decline the request through `client.declinePhone(request)`. `ApprovalSheet` starts focus on its "Approve sudo" heading, and when the overlay closes `StreamScreen` posts `ScreenChanged` so VoiceOver is back on the session. The modal trait stays in `StreamScreen`, so the Mac list's system sheet and `ContentView` are unchanged. Issue 168's `approvalPage()` placement is kept as it was.

## Verified

- `Tests/checks/approval-modal/run.sh`: 13 checks, 0 failed.
- `Tests/checks/approval-fold/run.sh`: 29 checks, 0 failed.
- `Tests/checks/repo-rules/run.sh`: 11 of 11 rules hold.
- `swiftc -parse` on `StreamScreen.swift` and `ApprovalSheet.swift`.

## Untested

- On-device iPhone Duo VoiceOver run. No simulator was opened and no Xcode app build was started here.
