#!/bin/bash
# AppShare's one-window share sends the approved app's sound (kind 43) only to the grant's
# recipient, while the grant includes sound and the recipient listens (kind 204); a Mirror's
# sound and microphone belong to one capture, and Full Mirror Stop fences them in order.
#   Tests/checks/scoped-audio/run.sh
#   Tests/checks/scoped-audio/run.sh --mutants   one-behavior mutants; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
