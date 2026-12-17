#!/bin/bash
# BrowserViewWire (Sources/SillHost/BrowserViewWire.swift) with StreamMessage.swift and main.swift.
#   Tests/checks/browser-view/run.sh             compile and run the check
#   Tests/checks/browser-view/run.sh --mutants   one-line mutants of BrowserViewWire.swift; each must fail it
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
