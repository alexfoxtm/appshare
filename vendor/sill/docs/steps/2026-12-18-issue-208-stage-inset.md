**Stage Manager window-button inset (2026-12-18, branch `issue-208-stage-inset` from main at 8a8594f8).**

Issue #208. The Mac list (`ConnectScreen.column`) and Choose a view (`ViewerModeChooser.header`) took the
window-button inset from the first foreground-active scene's key window. In Stage Manager every window in the
stage is foreground-active and key in its own scene, so two AppShare windows could take each other's coverage:
a windowed window could show its heading under the buttons, and a full-screen window could add 64 pt for no
reason.

## What changed

- `iOSClient/FullScreen.swift`: `WindowCoverageReader`, a zero-size `UIViewRepresentable` that reads the window
  holding its own view (`window.windowScene?.screen`, `window.convert(window.bounds, to: screen.coordinateSpace)`,
  `FullScreenPolicy.offered`) and reports changes on window moves, layout and safe-area changes, as
  `FullScreenEdges.Anchor.reportCoverage` does for the stream screen.
- `iOSClient/ContentView.swift`: `ViewerModeChooser` and `ConnectScreen` keep the coverage in
  `@State private var windowCoversScreen`, fed by `WindowCoverageReader` attached to their own view. Their
  heading insets still apply only to the heading (`ScopedHeaderLayout.windowButtonsInset - gutter` and
  `- layout.columnX`) on iOS 26 iPads while the window does not cover its screen; the rows, cards and mode cards
  keep their places. Neither walks `UIApplication.shared.connectedScenes` or picks `foregroundActive`/`keyWindow`.
- `Tests/checks/stage-manager-inset`: source check for the own-window wiring and parsing; updated the source
  assertions in `Tests/checks/windowed-connect-inset` to match. No device, simulator, Xcode app build, desktop
  switching, malformed pair-link notice, session pill, Settings or Galaxy code changed.

## Verified

- `Tests/checks/stage-manager-inset/run.sh`: passed.
- `Tests/checks/windowed-connect-inset/run.sh`: passed.
- `Tests/checks/repo-rules/run.sh`: passed.

## Untested

- Two AppShare windows on a 13-inch iPad Pro in Stage Manager, on the iPad alone and across an external display.
  No device or simulator was touched and no Xcode app build was started here.
