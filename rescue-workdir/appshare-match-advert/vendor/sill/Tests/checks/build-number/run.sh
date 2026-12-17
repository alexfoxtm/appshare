#!/bin/bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
python3 "$here/main.py" "$root/../../scripts/next-build-number.py" "$out"
