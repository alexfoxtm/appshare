#!/bin/bash
# MacTerminalShell (Sources/SillHost) and MacTerminal.AccessHint's detector (Sources/StreamProtocol)
# with PermissionChecklist's System Settings anchors, compiled as one module.
#   Tests/checks/terminal-shell/run.sh             compile and run the check
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
python3 "$here/../module.py" "$name" "$root" "$out/check"
