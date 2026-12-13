#!/bin/bash
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
swiftc -O Sources/SillHost/StageCaptureWindows.swift Sources/SillHost/WindowRestore.swift "$here/main.swift" -o "$out/check"
"$out/check"

# Exercise the production write and settle path with fixture AX and WindowServer responses.
stage=Sources/SillHost/VirtualStage.swift
sizer=Sources/SillHost/WindowSizer.swift
awk -v stage="$stage" -v sizer="$sizer" '
    /\/\/ SIZER_MOVE/ {
        copying = 0
        while ((getline line < sizer) > 0) {
            if (line ~ /func move\(_ p: Placement/) copying = 1
            if (line ~ /\/\/\/ Puts the window back/) break
            if (copying) print line
        }
        close(sizer)
        next
    }
    /\/\/ FRAME_COMPARISON/ {
        copying = 0
        while ((getline line < stage) > 0) {
            if (line ~ /private static func close\(/) copying = 1
            if (line ~ /private static func fmt\(/) break
            if (copying) print line
        }
        close(stage)
        next
    }
    /\/\/ STAGE_MOVE/ {
        copying = 0
        while ((getline line < stage) > 0) {
            if (line ~ /\/\/ \(6\) Place the window/) copying = 1
            if (copying && line ~ /let t0 = Date\(\)/) copying = 2
            if (copying == 2) print line
            if (copying == 2 && line ~ /live = moved/) break
        }
        close(stage)
        next
    }
    { print }
' "$here/refit.swift.in" > "$out/refit.swift"
swiftc -O "$out/refit.swift" -o "$out/refit"
"$out/refit"
