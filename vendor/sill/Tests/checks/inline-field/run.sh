#!/bin/bash
#   Tests/checks/inline-field/run.sh            the check
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
python3 "$here/../module.py" "$name" "$root" "$out/check"
