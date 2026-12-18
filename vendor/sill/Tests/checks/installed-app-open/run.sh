#!/bin/bash
# InstalledAppOpen (Sources/SillHost/InstalledAppOpen.swift): the installed row's press opens an app
# without activating it, starts no second copy of a running one, and shares nothing.
#   Tests/checks/installed-app-open/run.sh
#   Tests/checks/installed-app-open/run.sh --mutants   one-behavior mutants; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
