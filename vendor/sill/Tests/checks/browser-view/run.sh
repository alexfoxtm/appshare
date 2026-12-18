#!/bin/bash
# The browser view's wire (BrowserViewWire.swift): its setting, routes, token match, local peers, SPS,
# codec string, hvcC, init and media segments, sample normalization, timeline, pacing, release and
# records.
#   Tests/checks/browser-view/run.sh             compile and run the check
#   Tests/checks/browser-view/run.sh --mutants   one-line mutants of the wire; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
swiftc -O "$root/Sources/SillHost/BrowserViewWire.swift" "$root/Sources/StreamProtocol/StreamMessage.swift" "$here/main.swift" -o "$out/check"
"$out/check"
