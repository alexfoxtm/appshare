#!/bin/bash
# One live exact offer's installed-row open: InstalledOfferOpen resolves the id on the catalog that
# minted it and opens the app through an injected opener, and StreamCoordinator.swift and
# StreamServer.swift are read as text for the wiring that lets the ask in and the reply out.
#   Tests/checks/installed-offer-open/run.sh
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
CHECK_ROOT="$root" python3 "$here/../module.py" "$name" "$root" "$out/check"
