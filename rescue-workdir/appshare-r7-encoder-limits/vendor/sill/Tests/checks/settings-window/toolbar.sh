#!/bin/bash
# Run the production tab controller with synthetic panes in a hidden native window.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
source_file="${SETTINGS_TOOLBAR_SOURCE:-$root/Sources/SillMenuBar/SettingsWindow.swift}"
python3 - "$source_file" "$out/ToolbarController.swift" <<'PY'
from pathlib import Path
import sys

source = Path(sys.argv[1]).read_text()
# The tab list, the sidebar, the tab controller and the window controller, up to WindowPlacement.
part = source[source.index("enum SettingsTab:"):source.index("/// Settings, owned by AppKit")]
window = source[source.index("/// Settings, owned by AppKit"):source.index("/// Where Sill's windows appear")]
Path(sys.argv[2]).write_text("import AppKit\nimport Combine\nimport SwiftUI\n" + part + window)
PY
cp "$here/toolbar.swift" "$out/main.swift"
swiftc "$out/ToolbarController.swift" "$out/main.swift" "$root/Sources/StreamProtocol/DesignTokens.swift" "$root/Sources/SillMenuBar/SettingsWindowFit.swift" -o "$out/toolbar-check"
"$out/toolbar-check"
