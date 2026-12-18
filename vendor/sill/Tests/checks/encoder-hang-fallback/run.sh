#!/bin/bash
# EncoderHangFallback (Sources/SillHost/StreamCoordinator.swift, encoderHung): a hardware hang in
# a single-window share or a Full Screen Mirror turns on the software fallback before the session
# is reset, under the same guard as the launch probe and the rest of the hang path, so the next
# pick starts on the software encoder; a software encoder's own hang still ends the session.
#   Tests/checks/encoder-hang-fallback/run.sh             read the source as text and check the order
#   Tests/checks/encoder-hang-fallback/run.sh --mutants   one-behavior mutants; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
swiftc -O "$here/main.swift" -o "$out/check"
CHECK_ROOT="$root" "$out/check"
