#!/bin/bash
# Scoped capture's deadlines and recovery, and the ordinary capture's restart rule:
# the supplied deadlines or the 5 s start and 3 s stop defaults, late successes retired,
# and CaptureRestart's causes, six-try schedule, picks, locks and display waits.
#   Tests/checks/scoped-capture/run.sh
#   Tests/checks/scoped-capture/run.sh --mutants   one-behavior mutants; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
