#!/bin/bash
# The Dock's pure part (iOSClient/MirrorDock.swift): its tiles in Full Screen Mirror and in windows mode,
# the current one, which tiles can act, when the Dock and its handle show, and the handle's tap and swipe.
#   Tests/checks/mirror-dock/run.sh             compile and run the check
#   Tests/checks/mirror-dock/run.sh --mutants   one-line mutants of MirrorDock.swift; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
