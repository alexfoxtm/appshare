#!/bin/bash
# The once-a-second Mirror pressure sweep: its wiring in StreamServer.swift and
# StreamCoordinator.swift read as text, and the per-second path run with the real
# ViewerCredit, MirrorPressure and AutoStreamPolicy.
#   Tests/checks/mirror-sweep/run.sh
#   Tests/checks/mirror-sweep/run.sh --mutants   one-behavior mutants; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
CHECK_ROOT="$root" python3 "$here/../module.py" "$name" "$root" "$out/check"
