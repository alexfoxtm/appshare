#!/bin/bash
# The live exact offer's installed page: StreamCoordinator.swift read as text for its wiring, and
# InstalledPickerSection built from a fixture catalog for the page itself. A kind 202 catalog ask
# publishes the installed page for that offer on the window list; the running-window picker is
# never relabelled as the installed catalog.
#   Tests/checks/exact-offer-installed-page/run.sh
#   Tests/checks/exact-offer-installed-page/run.sh --mutants   one-behavior mutants; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
CHECK_ROOT="$root" python3 "$here/../module.py" "$name" "$root" "$out/check"
