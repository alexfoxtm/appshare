#!/bin/bash
# The live drag of a one-window share's divider (Sources/SillHost/ScopedDividerStroke.swift and
# Sources/StreamProtocol/ScopedDivider.swift, Hello.scopedDivider, WindowList.scopedDivider, kind 205):
# the frozen wire and its validation, what counts as a verified left-sidebar divider, the normalized
# rectangle, the clamped horizontal pointer and corridor, and one stroke's press, drag, release,
# cancel, ignored steps, anchor slack and expiry.
#   Tests/checks/scoped-divider/run.sh
#   Tests/checks/scoped-divider/run.sh --mutants   one-behavior mutants; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
