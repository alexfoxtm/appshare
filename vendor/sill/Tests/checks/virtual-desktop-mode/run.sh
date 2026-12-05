#!/bin/bash
# VirtualDesktopMode on its own: host approval, one recipient, a dedicated display, and the
# Mac-only 5/30 s display hold after the grant has already ended.
#   Tests/checks/virtual-desktop-mode/run.sh
#   Tests/checks/virtual-desktop-mode/run.sh --mutants
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py"; exit; fi
swiftc -O -package-name sill Sources/SillHost/VirtualDesktopMode.swift Sources/SillHost/StreamRate.swift \
  Sources/SillHost/DisplayTopology.swift Sources/StreamProtocol/DesktopDisplays.swift \
  "$here/../swift-source-tokens.swift" "$here/main.swift" -o "$out/check"
"$out/check"
