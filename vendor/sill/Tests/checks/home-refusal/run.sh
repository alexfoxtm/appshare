#!/bin/bash
# The home card's refusal path: a wrong code stays on the card under its field, and a refusal
# that sends the person to the Mac's row folds the card back to the rows with its line as the
# status line above that row, spoken by VoiceOver (AppShare issue 195). Python only; reads files.
#   Tests/checks/home-refusal/run.sh             check the rules
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
python3 "$here/rules.py" "$root"
