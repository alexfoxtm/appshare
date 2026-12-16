#!/bin/bash
# End-to-end delivery of a Mirror field hint: synthetic Hello/WindowList metadata,
# a tagged release, ScopedFocusSampler over a blank NSTextField's AX answers, the
# kind 207 wire, the viewer's acceptance rule and the stamped input back.
#   Tests/checks/scoped-field-focus-delivery/run.sh             compile and run
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
python3 "$here/../module.py" "$name" "$root" "$out/check"
