#!/bin/bash
# The phone microphone's packets on the wire (kind 48, Sources/StreamProtocol/Microphone.swift): PCM s16le,
# 48 kHz, mono, 480 frames (10 ms), 960 bytes, ten packets a write; one full write within the 16 KB cap and
# two not; the unsent bound of two messages from those 10 ms packets; the PCM epoch's fields and every change
# refused. Sources/StreamProtocol compiled as one module with the check.
#   Tests/checks/mic-pcm-contract/run.sh             compile and run the check
#   Tests/checks/mic-pcm-contract/run.sh --mutants   one-line mutants of the PCM contract; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
swiftc -O -package-name sill Sources/StreamProtocol/*.swift "$here/main.swift" -o "$out/check"
"$out/check"
