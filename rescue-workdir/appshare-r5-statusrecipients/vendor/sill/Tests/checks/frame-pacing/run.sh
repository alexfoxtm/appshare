#!/bin/bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
swiftc -O "$root/Sources/SillHost/FramePacing.swift" "$root/Sources/StreamProtocol/StreamMessage.swift" "$here/main.swift" -o "$out/check"
"$out/check"
