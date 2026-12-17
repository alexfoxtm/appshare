#!/bin/bash
# InstalledPickerSection (Sources/SillHost/InstalledPickerSection.swift): the installed section of
# a window list from an InstalledOfferCatalog offer, exactly {id, app, title} rows with opaque ids,
# optional encoded icons, and no bundle id, path, pid or window number.
#   Tests/checks/installed-picker-section/run.sh
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
python3 "$here/../module.py" "$name" "$root" "$out/check"
