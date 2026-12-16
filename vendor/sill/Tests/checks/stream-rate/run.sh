#!/bin/bash
# StreamRate (Sources/SillHost/StreamRate.swift) on its own: the frame rate a hardware stream asks of
# the encoder at its size.
#   Tests/checks/stream-rate/run.sh             compile and run the check
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
swiftc -O Sources/SillHost/StreamRate.swift "$here/main.swift" -o "$out/check"
"$out/check"
