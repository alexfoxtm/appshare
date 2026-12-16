#!/bin/bash
# CaptureAccessGate and CaptureReadiness (Sources/SillHost/CaptureReadiness.swift): the host's one rule for
# "may AppShare capture now", driven with fake ScreenCaptureKit outcomes and a fake clock. No ScreenCaptureKit,
# no TCC, no window, no device: allowed, refused, timeout, stale, preflight true→false revocation, late probes.
#   Tests/checks/capture-readiness/run.sh             compile and run
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
swiftc -O -package-name SillHost Sources/SillHost/CaptureReadiness.swift "$here/main.swift" -o "$out/check"
"$out/check"
