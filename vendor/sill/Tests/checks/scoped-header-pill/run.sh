#!/bin/bash
# ScopedHeaderLayout (iOSClient/ScopedHeaderLayout.swift): the windowed iPad header keeps the
# 64 pt window-button inset on the leading edge only, keeps 12 pt on the trailing edge and full
# screen, and uses the compact session pill on narrow windows (issue #141). Reads
# iOSClient/StreamScreen.swift and iOSClient/PillSessionMenu.swift to check the wiring.
#   Tests/checks/scoped-header-pill/run.sh             compile and run the check
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
python3 "$here/../module.py" "$name" "$root" "$out/check"
