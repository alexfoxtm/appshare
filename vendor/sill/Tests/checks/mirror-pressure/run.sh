#!/bin/bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
swiftc -O "$root/Sources/SillHost/FramePacing.swift" "$root/Sources/SillHost/MirrorPressure.swift" "$here/main.swift" -o "$out/check"
"$out/check"
