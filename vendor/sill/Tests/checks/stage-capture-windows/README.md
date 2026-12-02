# `stage-capture-windows`

**Checks:** The ordinary Virtual Display filter policy with two synthetic processes that share a bundle identifier. The selected process keeps its window and its on-stage popover. The first process stays excluded even if only the raw window list reports it. No WindowServer or ScreenCaptureKit calls are made.

**Compiles:** `Sources/SillHost/StageCaptureWindows.swift` with `main.swift` (`swiftc -O`, `run.sh`).
