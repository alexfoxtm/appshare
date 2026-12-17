#!/bin/bash
# PopOutPolicy (iOSClient): which new window answers which pop-out ask, and what the pop-out shows.
#   Tests/checks/popout-policy/run.sh             compile and run the check
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
python3 "$here/../module.py" "$name" "$root" "$out/check"
