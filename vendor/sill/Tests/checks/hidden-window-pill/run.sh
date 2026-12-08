#!/bin/bash
# HiddenWindowMarker (iOSClient/HiddenWindowPill.swift): which main-list rows show the Hidden capsule.
#   Tests/checks/hidden-window-pill/run.sh
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
swiftc -O -D HIDDEN_PILL_CHECK iOSClient/HiddenWindowPill.swift "$here/main.swift" -o "$out/check"
"$out/check"
