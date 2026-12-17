#!/bin/bash
# MacTerminalShell (Sources/SillHost) and MacTerminal.AccessHint's detector (Sources/StreamProtocol)
# with PermissionChecklist's System Settings anchors, compiled as one module.
#   Tests/checks/terminal-shell/run.sh             compile and run the check
#   Tests/checks/terminal-shell/run.sh --mutants   one-line mutants of the shell choice, the detector and the anchors; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
