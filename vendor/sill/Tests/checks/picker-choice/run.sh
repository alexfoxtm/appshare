#!/bin/bash
# The local chooser's destination retention and window labels
# (Sources/SillMenuBar/ScopedShareWindow.swift), extracted verbatim and compiled without
# its SwiftUI views; Send File's picker uses the same rule.
#   Tests/checks/picker-choice/run.sh
#   Tests/checks/picker-choice/run.sh --mutants   one-behavior mutants; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
rm -f "$out/check"
python3 "$here/extract.py" "$root/Sources/SillMenuBar/ScopedShareWindow.swift" "$out/Selection.swift"
cp "$here/main.swift" "$out/main.swift"
swiftc -O "$out/Selection.swift" "$out/main.swift" -o "$out/check" || exit 1
"$out/check"
