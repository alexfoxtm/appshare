#!/bin/bash
# InstalledOfferCatalog (Sources/SillHost/InstalledOfferCatalog.swift) on a fake applications
# folder: user-facing apps get opaque ids; Sill, helpers, services and background-only apps are
# left out; a repeated, foreign or stale id resolves to nothing.
#   Tests/checks/installed-offer-catalog/run.sh
#   Tests/checks/installed-offer-catalog/run.sh --mutants   one-behavior mutants; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
swiftc -O Sources/SillHost/InstalledApps.swift Sources/SillHost/InstalledOfferCatalog.swift \
    "$here/main.swift" -o "$out/check"
"$out/check"
