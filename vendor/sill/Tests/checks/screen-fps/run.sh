#!/bin/bash
# The rate a session asks its Mac for belongs to its own window's screen (issue #209):
# ScreenRatePolicy on its own, then the callers' wiring read as source text. No simulator, no app build.
#   Tests/checks/screen-fps/run.sh             compile and run the check
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
swiftc -O iOSClient/ScreenRatePolicy.swift "$here/main.swift" -o "$out/check"
"$out/check"
