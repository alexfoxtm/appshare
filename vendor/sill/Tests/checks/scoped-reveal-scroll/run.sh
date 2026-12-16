#!/bin/bash
# ScopedRevealScroll.swift as one module with main.swift.
#   Tests/checks/scoped-reveal-scroll/run.sh            compile and run the check
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
python3 "$here/../module.py" "$name" "$root" "$out/check"
