# `mic-trust-prompt`

**Checks:** the Mac's one-time microphone question for a paired phone (`Sources/SillMenuBar/MicrophoneTrustPrompt.swift`): Allow running the injected save once and settling the question only after it saved, a second Allow not asking again, Don't Allow saving nothing and leaving the pairing as it was, and a failed save keeping the question open for another try.

**Compiles:** `Sources/SillMenuBar/MicrophoneTrustPrompt.swift` as one module with `main.swift` (`-package-name sill`), AppKit coming from the SDK.
