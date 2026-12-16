#!/bin/bash
# PointerPresence (iOSClient/PointerPresence.swift), with StreamFit for the edge the pad parks on: what the device's one pointer sprite
# shows, row by row of docs/pointer-visibility-plan.md's "What the device draws" (the Mac's pointer,
# the portrait trackpad's, never the Pencil's by default, both flips); when a report from the Mac
# (kind 26) is fresh; the network queue's feed (who has the pointer, the anchor's newest-wins,
# re-seeds, a hand-over's carry-over and its restatements); and the portrait pad's cursor (a
# stroke's start, the re-seed after the Mac took the pointer or moved it on under a resting finger).
#   Tests/checks/pointer-presence/run.sh             compile and run the check
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
swiftc -O iOSClient/PointerPresence.swift iOSClient/StreamFit.swift iOSClient/StreamZoom.swift "$here/main.swift" -o "$out/check"
"$out/check"
