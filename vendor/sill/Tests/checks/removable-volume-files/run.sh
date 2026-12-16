#!/bin/bash
# RemovableVolumesAccess (Sources/SillMenuBar): TCC's answer read as an access, the row's words,
# a received-files folder on another disk, and the warning while Removable Volumes is refused.
# Compiled on its own with swiftc (the standard library and Darwin only).
#   Tests/checks/removable-volume-files/run.sh             compile and run the check
#   Tests/checks/removable-volume-files/run.sh --mutants   one-line mutants of RemovableVolumesAccess.swift; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
rm -f "$out/check"
"$here/build.sh" "$root" "$out/check"
[ -x "$out/check" ] || { echo "$name: did not compile" >&2; exit 1; }
"$out/check"
