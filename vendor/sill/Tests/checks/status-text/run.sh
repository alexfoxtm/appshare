#!/bin/bash
# The Mac status menu's words (StatusText): idle is one status line with no paragraph under it, the
# discoverable name kept for its help tag; connected, streaming, error and permission states keep their card.
#   Tests/checks/status-text/run.sh             compile and run the check
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
python3 "$here/../module.py" "$name" "$root" "$out/check"
