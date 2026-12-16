#!/bin/bash
# MicrophoneReaders (which readers of AppShare Microphone are the granted app's, so count as demand and hear
# the feed) and MicrophoneRoute (a share's optional, temporary default-input route) with fake process facts
# and a fake Core Audio: no audio device is opened and no default is changed.
#   Tests/checks/mic-route/run.sh             compile and run the check
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
swiftc -O Sources/SillHost/MicrophoneReaders.swift Sources/SillHost/MicrophoneRoute.swift "$here/main.swift" -o "$out/check"
"$out/check"
