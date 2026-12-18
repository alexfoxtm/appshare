#!/bin/bash
# CaptureAccessGate and CaptureReadiness (Sources/SillHost/CaptureReadiness.swift) with the panel's own
# readiness mapping (Sources/SillMenuBar/StatusPanelReadiness.swift): the host's one rule for
# "may AppShare capture now", driven with fake ScreenCaptureKit outcomes and a fake clock. No ScreenCaptureKit,
# no TCC, no window, no device: allowed, refused, timeout, stale, preflight true→false revocation, late probes,
# and an uncounted ready never reading as no windows.
#   Tests/checks/capture-readiness/run.sh             compile and run
#   Tests/checks/capture-readiness/run.sh --mutants   one-line mutants of CaptureReadiness.swift; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
swiftc -O -package-name SillHost Sources/SillHost/CaptureReadiness.swift Sources/SillMenuBar/StatusPanelReadiness.swift "$here/main.swift" -o "$out/check"
"$out/check"
