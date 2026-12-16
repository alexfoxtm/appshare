#!/bin/bash
# AudioPacketizer (Sources/SillAudio/AudioPacketizer.swift) and the host's rules around it
# (Sources/SillHost/AudioSourceRule.swift), on their own: how the Mac's sound becomes packet-sized blocks
# with their stamps (docs/audio-plan.md §4.3, H3): the packet size from the first
# chunk, the stamps against each chunk's anchor, the continuity tolerance, gaps that end a segment
# with nothing flushed or filled, a format change; AudioSourceRule's table; PCMLayout's conversions to
# interleaved stereo; the first minute's tally of the capture's time stamps.
#   Tests/checks/audio-packetizer/run.sh             compile and run the check
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
swiftc -O Sources/SillAudio/AudioPacketizer.swift Sources/SillHost/AudioSourceRule.swift "$here/main.swift" -o "$out/check"
"$out/check"
