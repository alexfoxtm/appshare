#!/bin/bash
# The live up-step sweep is opt-in and too slow for this run. This checks the parser.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
python3 "$root/Scripts/pacing/upstep-sweep.py" --self-test
