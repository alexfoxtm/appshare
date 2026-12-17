#!/bin/bash
# The device's side of AppShare's native slider in App Windows (kind 219): iOSClient/ScopedSliderModel.swift with the
# StreamProtocol sources.
#   Tests/checks/scoped-slider-client/run.sh
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
python3 "$here/../module.py" "$name" "$root" "$out/check"
