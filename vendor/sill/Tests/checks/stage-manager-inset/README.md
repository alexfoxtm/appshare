# `stage-manager-inset`

**Checks:** "Your Macs", "Add a Mac" and "Choose a view" read the window-button inset from their own window in Stage Manager (issue #208). `ViewerModeChooser` and `ConnectScreen` report coverage with `WindowCoverageReader` and keep the inset on the heading only, without walking `connectedScenes`, `foregroundActive` or `keyWindow`. `WindowCoverageReader` reads its view's `window`, converts that window's bounds to its screen and asks `FullScreenPolicy.offered`, as `FullScreenEdges.Anchor.reportCoverage` does, updating on window moves, layout and safe-area changes. Reads `ContentView.swift` and `FullScreen.swift` as source text and parses them.

**Compiles:** nothing: `stage-manager-inset.py` (Python) reads `iOSClient/ContentView.swift` and `iOSClient/FullScreen.swift`, and `swiftc -parse` checks their syntax.
