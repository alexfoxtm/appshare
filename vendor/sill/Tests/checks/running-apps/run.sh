#!/bin/bash
# RunningApps (Sources/SillHost/RunningApps.swift): which running apps the Running list shows.
# A regular app with no process id is one row, and a helper that owns its window is that row's choice.
#   Tests/checks/running-apps/run.sh
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
python3 "$here/../module.py" "$name" "$root" "$out/check"
