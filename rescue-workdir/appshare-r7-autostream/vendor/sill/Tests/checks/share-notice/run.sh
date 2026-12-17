#!/bin/bash
# The live share's warning in the native menu (Sources/SillMenuBar/StatusItemController.swift) and
# its exact-owner rule (Sources/SillHost/LiveShareNote.swift), compiled without AppKit.
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
rm -f "$out/check"
python3 "$here/extract.py" "$root/Sources/SillMenuBar/StatusItemController.swift" "$out/ShareNotice.swift"
cp "$root/Sources/SillHost/LiveShareNote.swift" "$out/LiveShareNote.swift"
cp "$here/main.swift" "$out/main.swift"
swiftc -O -package-name AppShare "$out/LiveShareNote.swift" "$out/ShareNotice.swift" "$out/main.swift" -o "$out/check" || exit 1
"$out/check"
