#!/bin/bash
# The local chooser's destination retention and window labels
# (Sources/SillMenuBar/ScopedShareWindow.swift), extracted verbatim and compiled without
# its SwiftUI views; Send File's picker uses the same rule.
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
rm -f "$out/check"
python3 "$here/extract.py" "$root/Sources/SillMenuBar/ScopedShareWindow.swift" "$out/Selection.swift"
cp "$here/main.swift" "$out/main.swift"
swiftc -O "$out/Selection.swift" "$out/main.swift" -o "$out/check" || exit 1
"$out/check"
