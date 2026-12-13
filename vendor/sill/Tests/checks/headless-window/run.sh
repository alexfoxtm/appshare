#!/bin/bash
# HeadlessWindowPolicy (Sources/SillHost/HeadlessWindowPolicy.swift) with DesktopDisplays: a logged-in
# Mac with no functioning physical display stages the exact approved window, and restores it on stop,
# disconnect, off-console, capture failure, a returned screen, or the system removing the display.
#   Tests/checks/headless-window/run.sh             compile and run the check
#   Tests/checks/headless-window/run.sh --mutants   one-line mutants of HeadlessWindowPolicy.swift
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
rm -f "$out/check"
"$here/build.sh" "$root" "$out/check"
[ -x "$out/check" ] || { echo "$name: did not compile" >&2; exit 1; }
"$out/check"
