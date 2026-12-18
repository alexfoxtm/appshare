#!/bin/bash
# Approval sheet on the iPhone Duo (issue 168): the overlayPage placement keeps the comparison and
# buttons together off the active fold in the book and laptop poses, both before and during a
# session, and the closed cover keeps one card.
#   Tests/checks/approval-fold/run.sh   compile and run the check
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
swiftc -O iOSClient/DuoPosture.swift Sources/StreamProtocol/DesignTokens.swift "$here/main.swift" -o "$out/check"
"$out/check"
