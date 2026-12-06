#!/bin/bash
# AppShare's Mac Dock (kind 218): the wire both ways, the host's per-session catalogs and what an open may resolve
# to, the Dock's own order, the saved pinned apps, and the window picker's grant for an App Windows open.
#   Tests/checks/mac-dock/run.sh             compile and run the check
#   Tests/checks/mac-dock/run.sh --mutants   one-line mutants of MacDockOffers.swift and MacDock.swift; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
