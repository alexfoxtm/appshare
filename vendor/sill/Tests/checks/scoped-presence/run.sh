#!/bin/bash
# A shared window's presence (Sources/SillHost/CatalogWindows.swift) and the paths that keep, rebind or
# end a share: minimised, on another Space, hidden, or a failed window-server enumeration is not a
# closed window. Reads ScopedShare.swift and StreamCoordinator.swift to bind the model to their lines.
#   Tests/checks/scoped-presence/run.sh             compile and run the check
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
