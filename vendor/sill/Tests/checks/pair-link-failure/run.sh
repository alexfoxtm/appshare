#!/bin/bash
# A malformed outside appshare://pair link must show a visible, spoken failure on the connect screen
# and over a session, must never replace a running pairing, and a valid link must still wait for
# LinkConfirmation (AppShare issue 193). Python only; reads files, writes nothing.
#   Tests/checks/pair-link-failure/run.sh             check the rules
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
python3 "$here/rules.py" "$root"
