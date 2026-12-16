#!/bin/bash
# LinkJudge (docs/remote-bundle-plan.md §6, H10): a device's link judged each second (fine, behind,
# stalled), the carried rate, the suggestion and the host's lines.
#   Tests/checks/link-judge/run.sh             compile and run the check
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
rm -f "$out/check"
"$here/build.sh" "$root" "$out/check"
[ -x "$out/check" ] || { echo "$name: did not compile" >&2; exit 1; }
"$out/check"
