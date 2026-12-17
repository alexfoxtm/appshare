#!/bin/bash
# Approval codec, shared by Swift, C, and the PAM module. The vectors are the oracle.
#   Tests/checks/approval/run.sh             compile and run the check
#   Tests/checks/approval/run.sh --mutants   one-line mutants of the codec, gate, broker and verifier; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../common.sh
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
sdk="$(xcrun --sdk macosx --show-sdk-path)"
xcrun swiftc -O -o "$out/approval-swift" \
    Sources/ApprovalCore/Approval.swift \
    Sources/ApprovalCore/ApprovalAttestation.swift \
    Tests/checks/approval/main.swift
"$out/approval-swift" "$here/vectors.txt"
clang -fblocks -O2 -Wall -Werror -isysroot "$sdk" -mmacosx-version-min=14.0 \
    -I Sources/pam_appshare \
    Tests/checks/approval/test_approval.c \
    Sources/pam_appshare/approval_codec.c \
    Sources/pam_appshare/approval_verify.c \
    Sources/pam_appshare/pam_appshare.c \
    -framework Security -framework SystemConfiguration -framework CoreFoundation \
    -lpam \
    -o "$out/approval-c"
"$out/approval-c" "$here/vectors.txt"
echo "approval: ok"
