#!/bin/bash
# Approve sudo VoiceOver modal over a session (issue 167): focus stays in the approval sheet,
# the escape gesture and Esc decline, the session is hidden while it shows, and focus returns on
# close. The sheet keeps issue 168's Duo page placement.
#   Tests/checks/approval-modal/run.sh   compile and run the check
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
swiftc -O "$here/main.swift" -o "$out/check"
"$out/check"
