#!/bin/bash
# MicrophoneReaders (which readers of AppShare Microphone are the granted app's, so count as demand and hear
# the feed) and MicrophoneRoute (a share's optional, temporary default-input route) with fake process facts
# and a fake Core Audio: no audio device is opened and no default is changed.
#   Tests/checks/mic-route/run.sh             compile and run the check
#   Tests/checks/mic-route/run.sh --mutants   one-line mutants of both files; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
swiftc -O -package-name sill -D MIC_KEEPER_CHECK Sources/SillHost/MicrophoneReaders.swift Sources/SillHost/MicrophoneRoute.swift Sources/SillHost/MicrophoneKeeper.swift "$here/main.swift" -o "$out/check"
"$out/check"
