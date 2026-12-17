#!/bin/bash
# The phone microphone indicator: the arbiter's rules compiled and run, the mirror audio notice
# round-tripped from the protocol's own type, and the menu-bar wiring read as text (the item itself
# is a status item, which this check never creates).
#   Tests/checks/phone-mic-indicator/run.sh             compile and run the check
#   Tests/checks/phone-mic-indicator/run.sh --mutants   one-line mutants of the arbiter, the notice and the text read here; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi

# Switcher.swift needs the whole protocol module to compile, so it is only parsed here; the one
# type this check executes is lifted out of it exactly as written.
swiftc -parse Sources/StreamProtocol/Switcher.swift
python3 - Sources/StreamProtocol/Switcher.swift "$out/MirrorAudioState.swift" <<'PY'
import sys
source = open(sys.argv[1]).read()
start = source.index("public struct MirrorAudioState")
depth = 0
for end in range(start, len(source)):
    if source[end] == "{": depth += 1
    elif source[end] == "}":
        depth -= 1
        if depth == 0: break
open(sys.argv[2], "w").write("import Foundation\n" + source[start:end + 1] + "\n")
PY
swiftc -O -package-name sill Sources/SillMenuBar/PhoneMicrophoneIndicator.swift \
    "$out/MirrorAudioState.swift" "$here/main.swift" -o "$out/check"
"$out/check"
