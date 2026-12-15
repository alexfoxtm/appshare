# `stage-capture-windows`

**Checks:** Ordinary Virtual Display with two synthetic processes that share a bundle identifier. The selected window and its verified on-stage dialog stay eligible. The raw snapshot still contains an independent same-process document and an outgoing window whose return was delayed or refused, and policy excludes both. The check also covers pointer ownership across capture and authenticated route changes, exact fallback publication, and the original frame of a verified fit. It runs without WindowServer, Accessibility, or ScreenCaptureKit calls.

**Compiles:** `Sources/SillHost/StageCaptureWindows.swift` and `Sources/SillHost/WindowRestore.swift` with `main.swift` (`swiftc -O`, `run.sh`).

The rotation fixture compiles the production move and settle code with a simulated AX and WindowServer. It checks an old landscape frame after a portrait request and a withdrawal between the retry's size and position writes.
