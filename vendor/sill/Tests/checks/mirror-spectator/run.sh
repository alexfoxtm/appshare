#!/bin/bash
# The independent Mirror viewers' pure rules (Sources/SillHost/ScopedPublication.swift): each viewer
# gets only its own frames, parameter sets and window list, two viewers keep separate generations and
# epochs, departure, replacement and Global Stop preserve other captures, and a departed owner's
# surviving viewer is promoted in place with a rotated input scope.
#   Tests/checks/mirror-spectator/run.sh
#   Tests/checks/mirror-spectator/run.sh --mutants   one-behavior mutants; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
