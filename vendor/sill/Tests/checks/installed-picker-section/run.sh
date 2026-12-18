#!/bin/bash
# InstalledPickerSection (Sources/SillHost/InstalledPickerSection.swift): the installed section of
# a window list from an InstalledOfferCatalog offer, exactly {id, app, title} rows with opaque ids,
# optional encoded icons, and no bundle id, path, pid or window number.
#   Tests/checks/installed-picker-section/run.sh
#   Tests/checks/installed-picker-section/run.sh --mutants   one-behavior mutants; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
