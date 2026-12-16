#!/bin/bash
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../../.." && pwd)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/scoped-task-ui.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT

for source in MenuFormat.swift MenuPolicy.swift ScopedTaskUI.swift; do
    sed '/^import StreamProtocol$/d' "$root/Sources/SillHost/$source" > "$scratch/$source"
done
swiftc -package-name sill "$root"/Sources/StreamProtocol/*.swift "$scratch"/*.swift "$here/main.swift" -o "$scratch/check"
"$scratch/check"
