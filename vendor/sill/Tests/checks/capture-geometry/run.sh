#!/bin/bash
# CaptureGeometryPolicy (Sources/SillHost/CaptureGeometryPolicy.swift): generations, buffers and
# stale input for a changing capture canvas (issue #340).
#   Tests/checks/capture-geometry/run.sh
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
python3 "$here/../module.py" "$name" "$root" "$out/check"
