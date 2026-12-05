#!/bin/bash
# Placement of windows on a Full Screen Mirror desktop card, and the decision to send that card.
#   Tests/checks/mirror-space-previews/run.sh
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
rm -f "$out/check"
python3 "$here/../module.py" "$name" "$root" "$out/check"
