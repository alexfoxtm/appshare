#!/bin/bash
# Draws every Mac view of the menu card and status panel, the pairing window, the cable notice,
# the window chooser and Settings into PNGs with fixture data: light and dark, increased contrast,
# 64-character names, the card in a narrow menu. No server, no permissions, no pairings, no window.
#   Tests/checks/mac-look/run.sh [PICTURES]   build, draw into PICTURES (default .build/checks/mac-look/looks)
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
mkdir -p "$out"
"$here/build.sh" "$root" "$out"
looks="${1:-$out/looks}"
mkdir -p "$looks"
"$out/check" "$looks"
