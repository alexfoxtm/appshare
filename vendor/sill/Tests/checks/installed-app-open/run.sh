#!/bin/bash
# InstalledAppOpen (Sources/SillHost/InstalledAppOpen.swift): the installed row's press opens an app
# without activating it, starts no second copy of a running one, and shares nothing.
#   Tests/checks/installed-app-open/run.sh
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
python3 "$here/../module.py" "$name" "$root" "$out/check"
