#!/bin/bash
# The phone microphone indicator: the arbiter's rules compiled and run, and the menu-bar wiring
# read as text (the item itself is a status item, which this check never creates).
#   Tests/checks/phone-mic-indicator/run.sh             compile and run the check
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
python3 "$here/../module.py" "$name" "$root" "$out/check"
