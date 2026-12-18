#!/bin/bash
# Send File's outcome in the native menu (Sources/SillMenuBar/StatusItemController.swift): the row
# each phase shows, its Cancel or Dismiss, and that old actions cannot touch a newer transfer.
#   Tests/checks/file-outcomes/run.sh             compile and run the check
#   Tests/checks/file-outcomes/run.sh --mutants   one-line mutants of the menu and the coordinator; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
rm -f "$out/check"
python3 "$here/extract.py" "$root" "$out/Menu.swift"
cp "$here/main.swift" "$out/main.swift"
swiftc -O -package-name sill "$out/Menu.swift" "$out/main.swift" -o "$out/check" || exit 1
"$out/check"
