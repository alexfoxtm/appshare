#!/bin/bash
# The reconnect hold in StreamCoordinator's claimBackgroundHold (issue #146): the hold survives a
# failed or not-yet-listed window lookup and a refused grant, the device is told, and only a grant
# clears it. Reads the source as text, so no Mac framework is needed.
#   Tests/checks/background-hold/run.sh             check the source
#   Tests/checks/background-hold/run.sh --mutants   one-line mutants of the claim; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py"; exit; fi
python3 "$here/check.py" "$root"
