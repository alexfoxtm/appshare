#!/bin/bash
# Stage Manager window-button inset (iOSClient/ContentView.swift and FullScreen.swift, issue 208):
# the Mac list and Choose a view read the inset from their own window, not another AppShare window.
#   Tests/checks/stage-manager-inset/run.sh   run the source check
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
python3 "$here/stage-manager-inset.py" "$root"
