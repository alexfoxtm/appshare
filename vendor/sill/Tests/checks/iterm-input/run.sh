#!/bin/bash
# iTerm2 input (Sources/SillHost/ITermBinding, ITermSessionInput, ITermLocalAPI, ITermWebSocket):
# the approved terminal session only, no input broadcast, stale targets, secure input and writes
# after revocation rejected, against a local socket fixture.
#   Tests/checks/iterm-input/run.sh
#   Tests/checks/iterm-input/run.sh --mutants   one-behavior mutants; each must fail it
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../../.." && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
scratch="$(mktemp -d "$out/iterm-check.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT

swiftc -swift-version 5 -emit-library -emit-module -module-name StreamProtocol \
    "$root/Sources/StreamProtocol/Input.swift" -o "$scratch/libStreamProtocol.dylib"
swiftc -swift-version 5 -I "$scratch" -L "$scratch" -lStreamProtocol \
    "$root"/Sources/SillHost/ITerm{Binding,SessionInput,LocalAPI,WebSocket}.swift "$here/main.swift" \
    -o "$scratch/check"
cd "$scratch"
python3 "$here/fixture.py" socket &
fixture=$!
trap 'kill "$fixture" 2>/dev/null || true; rm -rf "$scratch"' EXIT
for ((i=0; i<100; i++)); do
    [[ -S socket ]] && break
    sleep 0.02
done
DYLD_LIBRARY_PATH="$scratch" "$scratch/check" socket "$fixture"
wait "$fixture"
