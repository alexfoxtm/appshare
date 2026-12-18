#!/bin/bash
# TextInputFocusPolicy and TextInputFocus (Sources/SillHost, Sources/StreamProtocol), the Mac
# host's half of issue #398: which focused Accessibility elements take text (the issue's four
# roles, an element macOS marks editable, a terminal's view), the frame mapped into the shared
# display or window's own space (clipped, rounded, refused off it), only for the shared window,
# and the debounce that coalesces a burst and never repeats the sent state. Also kind 225 itself:
# TextInputFocus's JSON, its bounds, the kind table, every earlier kind unchanged.
#   Tests/checks/text-input-focus/run.sh             compile and run the check
#   Tests/checks/text-input-focus/run.sh --mutants   one-line mutants of TextInputFocusPolicy.swift
#                                                   and TextInputFocus.swift; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
