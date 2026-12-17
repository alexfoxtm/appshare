#!/bin/bash
# Two disposable paths: a verified share/save and cancellation, isolation and rejection.
#   Tests/checks/file-upload/run.sh             compile and run the check
#   Tests/checks/file-upload/run.sh --mutants   one-line mutants of the host receiver and store; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
work="$(mktemp -d "${TMPDIR:-/tmp}/appshare-upload.XXXXXX")"
trap 'rm -rf "$work"' EXIT
"$here/build.sh" "$root" "$work/check" "$work"
"$work/check" "$work"
python3 "$here/profiles.py" "$root/../.."
