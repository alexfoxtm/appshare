#!/bin/bash
# InstalledChooser (Sources/StreamProtocol/InstalledChooser.swift): the installed-app section's two
# kind 202 asks, `{"action":"request","allApps":true}` and `{"action":"open","offer":O,"id":C}` with
# exactly their keys and canonical distinct ids, and the one-shot open reply (opened, already open,
# could not open) with the Mac's bounded sentence. A malformed id is refused. StreamProtocol only.
#   Tests/checks/installed-chooser/run.sh             compile and run the check
#   Tests/checks/installed-chooser/run.sh --mutants   one-line mutants of InstalledChooser.swift; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
