# `pairing-overlay-toggle`

**Checks:** `PairingOverlay.linkActions` (iOSClient/PairingOverlay.swift, issue 194) disables the Enter Code Instead / Scan Code Instead control while `working` is true, matching `AddMacCard.pathToggle`. `working` is true only for `.working`, so after a failure or cancellation the toggle is enabled again. Cancel stays outside that disabled control and still calls `client.cancelPairing()`. Reads `PairingOverlay.swift` as source text and parses it with `swiftc -parse`.

**Compiles:** nothing: `pairing-overlay-toggle.py` (Python) reads `iOSClient/PairingOverlay.swift`, and `swiftc -parse` checks its syntax.
