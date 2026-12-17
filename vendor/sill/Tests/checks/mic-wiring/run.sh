#!/bin/bash
# The host wiring's pure rules (Sources/SillHost/MicrophoneReaders.swift and HALMicrophoneOutput.swift):
# the feed writer is never an allowed reader, the share and the phone's button are two owners of one
# binding and one route, and the pass-through never captures AppShare Microphone itself.
#   Tests/checks/mic-wiring/run.sh
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
swiftc -O -package-name sill Sources/SillHost/MicrophoneReaders.swift Sources/SillHost/MicrophoneOutput.swift \
    Sources/SillHost/MicrophoneTestHook.swift Sources/SillHost/Stats.swift Sources/SillHost/MicrophoneRoute.swift \
    Sources/SillHost/HALMicrophoneOutput.swift "$here/main.swift" -o "$out/check"
"$out/check"
