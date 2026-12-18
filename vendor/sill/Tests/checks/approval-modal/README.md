# `approval-modal`

**Checks:** Approve sudo over an iPhone Duo session (issue 167) stays modal for VoiceOver: `StreamScreen`'s approval overlay adds `.accessibilityElement(children: .contain)` and `.accessibilityAddTraits(.isModal)` like `PairingOverlay`, hides the session underneath while it covers it, and keeps the sheet's Duo page placement. The VoiceOver escape gesture and Esc both decline through `client.declinePhone(request)`, the `ApprovalSheet` starts VoiceOver focus on its "Approve sudo" heading, and closing approval posts `ScreenChanged` to return VoiceOver to the session. The modal trait stays out of `ApprovalSheet` so the Mac list's system sheet is unchanged. Reads `StreamScreen.swift` and `ApprovalSheet.swift` as source text.

**Compiles:** `Tests/checks/approval-modal/main.swift` alone; `iOSClient/StreamScreen.swift` and `iOSClient/ApprovalSheet.swift` are read as source text, not compiled or built.
