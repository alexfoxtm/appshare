# `approval-fold`

**Checks:** the sudo approval sheet stays on one `DuoPosture.overlayPage` page in the iPhone Duo's book and laptop poses, both over a session (`StreamScreen`) and before one (`ContentView`), and remains one full card on the closed cover. It models the page and padded card at the device's real book and laptop sizes and folds, ensures the active band is untouched by the card on either path, and reads `ApprovalSheet.swift`, `StreamScreen.swift`, and `ContentView.swift` as source text to pin the `overlayPage` wiring without adding a VoiceOver modal trait.

**Compiles:** `iOSClient/DuoPosture.swift` and `Sources/StreamProtocol/DesignTokens.swift` with `Tests/checks/approval-fold/main.swift` with swiftc. The three UI source files are read as source text, not compiled or built.
