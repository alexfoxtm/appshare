# `stage-capture-windows`

**Checks:** Ordinary Virtual Display with two synthetic processes that share a bundle identifier. The selected window and its verified on-stage dialog stay eligible. The raw snapshot still contains an independent same-process document and an outgoing window whose return was delayed or refused, and policy excludes both. The check also verifies the wiring that uses the policy for retention and input coverage. It runs without WindowServer, Accessibility, or ScreenCaptureKit calls.

**Compiles:** `Sources/SillHost/StageCaptureWindows.swift` with `main.swift` (`swiftc -O`, `run.sh`).
