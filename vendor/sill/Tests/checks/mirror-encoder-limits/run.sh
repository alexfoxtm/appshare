#!/bin/bash
# Mirror encoder limits (Sources/SillHost/AutoStreamPolicy.swift, StreamRate.swift and the sizing
# in HEVCEncoder.swift) on a 5K display: what one viewer's Auto, pressure and manual choices
# actually ask the HEVC encoder for.
#   Tests/checks/mirror-encoder-limits/run.sh             compile and run the check
#   Tests/checks/mirror-encoder-limits/run.sh --mutants   one-line mutants of the policy and rate; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
rm -f "$out/check"

# HEVCEncoder.output is private and its file links VideoToolbox, which a pure check never does:
# take the function (and none of its neighbours) from the file as it is, with the private Output
# struct it returns as a plain one of the same fields. A rename or a moved brace makes this fail
# to compile, never pass quietly.
if ! grep -q '^    private static func output(' Sources/SillHost/HEVCEncoder.swift; then
    echo "$name: HEVCEncoder.output is no longer in HEVCEncoder.swift; update the fixture's extraction" >&2
    exit 1
fi
{
    echo 'struct Output: Equatable { let width: Int; let height: Int; let fps: Int; let bitrateScale: Double }'
    sed -n '/private static func output(/,/^    }$/p' Sources/SillHost/HEVCEncoder.swift \
        | sed 's/private static func output(/func hevcOutput(/'
} > "$out/HEVCSizing.swift"
if ! grep -q 'StreamRate.capped' "$out/HEVCSizing.swift"; then
    echo "$name: the extracted sizing does not call StreamRate.capped; update the fixture's extraction" >&2
    exit 1
fi

if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi

swiftc -O Sources/SillHost/FramePacing.swift Sources/SillHost/MirrorPressure.swift \
    Sources/SillHost/AutoStreamPolicy.swift Sources/SillHost/StreamRate.swift \
    "$out/HEVCSizing.swift" "$here/main.swift" -o "$out/check"
"$out/check"
