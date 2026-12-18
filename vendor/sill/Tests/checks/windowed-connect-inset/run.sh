#!/bin/bash
# Windowed iPad connect-screen headings clear the system window buttons (issue #155): checks the
# heading and chooser inset rules over the named widths and reads ContentView.swift and
# AddMacCard.swift as source text for the wiring.
#   Tests/checks/windowed-connect-inset/run.sh             compile and run the check
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
python3 "$here/../module.py" "$name" "$root" "$out/check"
