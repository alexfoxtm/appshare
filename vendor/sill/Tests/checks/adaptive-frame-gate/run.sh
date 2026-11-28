#!/bin/bash
# Pure capture admission policy with a caller-supplied monotonic clock and synthetic frames.
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
swiftc -O Sources/SillHost/AdaptiveFrameGate.swift "$here/main.swift" -o "$out/check"
"$out/check"
