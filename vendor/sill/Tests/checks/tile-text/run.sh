#!/bin/bash
# ConnectScreen.macTile (iOSClient/ContentView.swift, #169): the Mac name and route keep 14 and 12 pt
# on one line at ordinary text sizes, and at an accessibility size take that size and wrap so the whole
# name shows on the Duo cover; the band stays 92 pt and VoiceOver keeps the row's label.
#   Tests/checks/tile-text/run.sh             check the tile's text
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
python3 "$here/tile-text.py" "$root"
