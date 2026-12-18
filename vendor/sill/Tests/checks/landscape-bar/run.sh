#!/bin/bash
# The landscape stream bar's VoiceOver region (issue #132): StreamScreen.Region names the TopBar
# Toolbar, once, and leaves its buttons and the Menus button with their own labels. Reads
# iOSClient/StreamScreen.swift as source text; does not compile or build the app.
#   Tests/checks/landscape-bar/run.sh             compile and run the check
#   Tests/checks/landscape-bar/run.sh --mutants   one-line mutants of StreamScreen.swift; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py"; exit; fi
swiftc -O "$here/main.swift" -o "$out/check"
"$out/check"
