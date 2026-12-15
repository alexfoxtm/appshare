#!/bin/bash
# Send File's outcome in the native menu (Sources/SillMenuBar/StatusItemController.swift): the row
# each phase shows, its Cancel or Dismiss, and that old actions cannot touch a newer transfer.
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
rm -f "$out/check"
python3 "$here/extract.py" "$root" "$out/Menu.swift"
cp "$here/main.swift" "$out/main.swift"
swiftc -O -package-name sill "$out/Menu.swift" "$out/main.swift" -o "$out/check" || exit 1
"$out/check"
