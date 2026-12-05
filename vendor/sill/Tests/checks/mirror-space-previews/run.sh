#!/bin/bash
# Placement of windows on a Full Screen Mirror desktop card, and the decision to send that card.
#   Tests/checks/mirror-space-previews/run.sh
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
rm -f "$out/check"
swiftc -O Sources/SillHost/MirrorSpacePreviews.swift "$here/main.swift" -o "$out/check"
"$out/check"
