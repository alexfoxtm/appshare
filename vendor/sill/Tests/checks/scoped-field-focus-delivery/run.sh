#!/bin/bash
# End-to-end delivery of a Mirror field hint: synthetic Hello/WindowList metadata,
# a tagged release, ScopedFocusSampler over a blank NSTextField's AX answers, the
# kind 207 wire, the viewer's acceptance rule and the stamped input back.
#   Tests/checks/scoped-field-focus-delivery/run.sh             compile and run
#   Tests/checks/scoped-field-focus-delivery/run.sh --mutants   one-line mutants; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
