#!/bin/bash
# The Settings pop-up adapter's middle truncation (Sources/SillMenuBar/AppSharePopUp.swift,
# look-parity row 16): what fits comes back unchanged, what does not is shortened in the middle
# so an app's name and a window's end stay visible. Compiles the production pop-up button class
# verbatim (AppKit only, no window) with this check's main.swift; `extract.py` leaves the
# surrounding SwiftUI adapter out.
#   Tests/checks/popup-truncation/run.sh             compile and run the check
#   Tests/checks/popup-truncation/run.sh --mutants   one-line mutants of the truncation; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
rm -f "$out/check"
python3 "$here/extract.py" "$root/Sources/SillMenuBar/AppSharePopUp.swift" "$out/Class.swift"
cp "$here/main.swift" "$out/main.swift"
swiftc -O "$out/Class.swift" "$out/main.swift" -o "$out/check" 2>&1 | grep -E "error" && exit 1
[ -x "$out/check" ] || { echo "$name: did not compile" >&2; exit 1; }
"$out/check"
