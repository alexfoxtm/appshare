#!/bin/bash
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../../.." && pwd)"
mkdir -p "$HOME/orca/tmp"
scratch="$(mktemp -d "$HOME/orca/tmp/iterm-check.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT

swiftc -swift-version 5 -emit-library -emit-module -module-name StreamProtocol \
    "$root/Sources/StreamProtocol/Input.swift" -o "$scratch/libStreamProtocol.dylib"
swiftc -swift-version 5 -I "$scratch" -L "$scratch" -lStreamProtocol \
    "$root"/Sources/SillHost/ITerm{SessionInput,LocalAPI,WebSocket}.swift "$here/main.swift" \
    -o "$scratch/check"
python3 "$here/fixture.py" "$scratch/socket" &
fixture=$!
trap 'kill "$fixture" 2>/dev/null || true; rm -rf "$scratch"' EXIT
for ((i=0; i<100; i++)); do
    [[ -S "$scratch/socket" ]] && break
    sleep 0.02
done
DYLD_LIBRARY_PATH="$scratch" "$scratch/check" "$scratch/socket" "$fixture"
wait "$fixture"
