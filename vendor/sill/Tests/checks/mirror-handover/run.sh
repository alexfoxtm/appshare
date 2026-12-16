#!/bin/bash
# Who takes the Mac's one Mirror slot: same-device replacement, Stop Control carry,
# and which waiting device moves up.
#   Tests/checks/mirror-handover/run.sh             compile and run the check
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
python3 "$here/../module.py" "$name" "$root" "$out/check"
