#!/bin/bash
# FileTransferCreditPolicy, FileSendSession, ViewerCredit, the file channel's update controls and
# AppleFileReceipt (see README.md): the credit allowance and send gate behind live video, exact
# ViewerCredit byte accounting, the sender's bounded window, non-moving idle deadlines and structured
# outcomes, and the private receipt's exact chunks, hash and cleanup. Compiled with its sources and
# SenderFixture.swift as one module (module.txt).
#   Tests/checks/file-transfer/run.sh             compile and run the check
#   Tests/checks/file-transfer/run.sh --mutants   one-line mutants of the checked sources; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
python3 "$here/../module.py" "$name" "$root" "$out/check"
