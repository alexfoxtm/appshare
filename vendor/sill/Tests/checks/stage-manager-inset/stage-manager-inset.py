"""Stage Manager window-button inset (iOSClient/ContentView.swift, FullScreen.swift): issue #208.

With two AppShare windows in Stage Manager, each scene is foreground-active and every window is
key in its own scene. The Mac list (ConnectScreen.column) and Choose a view
(ViewerModeChooser.header) must take the window-button inset from the view's own window, not the
first foreground scene's key window. WindowCoverageReader reads its view's window the way
FullScreenEdges.Anchor.reportCoverage does.
"""
import subprocess
import sys
from pathlib import Path

root = Path(sys.argv[1])
content_path = root / "iOSClient/ContentView.swift"
full_screen_path = root / "iOSClient/FullScreen.swift"
content = content_path.read_text()
full_screen = full_screen_path.read_text()

failures = 0


def check(ok, what):
    global failures
    if ok:
        print(f"ok   {what}")
    else:
        failures += 1
        print(f"FAIL {what}")


def block_from(text, marker):
    """The brace-delimited block starting at the first `{` after marker."""
    start = text.index(marker)
    brace = text.index("{", start)
    depth = 0
    for index in range(brace, len(text)):
        if text[index] == "{":
            depth += 1
        elif text[index] == "}":
            depth -= 1
            if depth == 0:
                return text[start:index + 1]
    raise ValueError(f"unclosed block after {marker}")


chooser = content[content.index("private struct ViewerModeChooser: View {"):
                  content.index("struct ContentView: View {")]
connect = content[content.index("struct ConnectScreen: View {"):
                  content.index("struct VersionLine: View {")]
reader = block_from(full_screen, "struct WindowCoverageReader: UIViewRepresentable {")

chooser_header = chooser[chooser.index("private var header: some View {"):
                          chooser.index("@ViewBuilder private func tileBody")]
column = connect[connect.index("private func column(_ layout: ConnectLayout) -> some View {"):
                 connect.index("@ViewBuilder private func rows(_ layout: ConnectLayout)")]

# Neither screen picks another window by walking the app's connected scenes.
for name, source in [("ViewerModeChooser", chooser), ("ConnectScreen", connect)]:
    check("UIApplication.shared.connectedScenes" not in source,
          f"{name} does not walk the app's connected scenes for window coverage")
    check(".activationState == .foregroundActive" not in source,
          f"{name} does not pick the first foreground-active scene")
    check(".keyWindow" not in source,
          f"{name} does not take another scene's key window")
    check("@State private var windowCoversScreen = true" in source,
          f"{name} holds its own window's screen coverage as view state")
    check("WindowCoverageReader(onCoverage: { windowCoversScreen = $0 })" in source,
          f"{name} reports its own window coverage through WindowCoverageReader")

# The inset still follows the view's own coverage and stays on the heading only.
check("UIDevice.current.userInterfaceIdiom == .pad" in chooser_header
      and "!windowCoversScreen" in chooser_header,
      "ViewerModeChooser.header uses the iOS 26 iPad windowed check on its own coverage")
check("ScopedHeaderLayout.windowButtonsInset - gutter" in chooser_header
      and ".padding(.leading, windowButtonsInset)" in chooser_header
      and ".padding(.horizontal" not in chooser_header,
      "ViewerModeChooser.header pads only the heading leading edge by the remaining inset")
check("UIDevice.current.userInterfaceIdiom == .pad" in column
      and "!windowCoversScreen" in column,
      "ConnectScreen.column uses the iOS 26 iPad windowed check on its own coverage")
check("ScopedHeaderLayout.windowButtonsInset - layout.columnX" in column
      and column.count(".padding(.leading, windowButtonsInset)") == 1,
      "ConnectScreen.column pads only the heading leading edge by the remaining inset")

# The reader follows FullScreenEdges.Anchor.reportCoverage on the view's own window.
check("UIViewRepresentable" in reader and "guard let window, let screen = window.windowScene?.screen" in reader,
      "WindowCoverageReader reads the screen of the window holding its view")
check("let frame = window.convert(window.bounds, to: screen.coordinateSpace)" in reader
      and "FullScreenPolicy.offered(window: frame, screen: screen.bounds)" in reader,
      "WindowCoverageReader measures its own window's coverage as FullScreenEdges does")
check("override func didMoveToWindow()" in reader and "reportCoverage()" in reader,
      "WindowCoverageReader reports coverage when it moves into a window")
check("override func layoutSubviews()" in reader and "override func safeAreaInsetsDidChange()" in reader,
      "WindowCoverageReader reports coverage on layout and safe-area changes")
check("UIApplication.shared.connectedScenes" not in reader
      and ".activationState == .foregroundActive" not in reader
      and ".keyWindow" not in reader,
      "WindowCoverageReader never picks another window or scene")
check("guard now != covers else { return }" in reader
      and "DispatchQueue.main.async { report(now) }" in reader,
      "WindowCoverageReader reports each coverage change on the main thread")

check("FullScreenPolicy.offered" not in content,
      "ContentView's screens no longer decide coverage from another window")

for path in [content_path, full_screen_path]:
    parsed = subprocess.run(["swiftc", "-parse", str(path)], capture_output=True, text=True)
    check(parsed.returncode == 0,
          f"{path.name} parses" + (f": {parsed.stderr.strip()}" if parsed.stderr.strip() else ""))

sys.exit(1 if failures else 0)
