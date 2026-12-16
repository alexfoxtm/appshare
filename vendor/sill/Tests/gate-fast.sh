#!/usr/bin/env bash
# FAST gate for the Mac, for one lane: only the checks your changed files reach.
# FULL gate, once per landing batch: Tests/gate-full.sh.
#
#   Tests/gate-fast.sh [path ...]
#
# With no paths it takes the branch's changes against $BASE (default fork/mac/0.7.0).
# A changed file under this checkout picks its work:
#   Tests/checks/<name>/**          that check
#   Sources, iOSClient, Scripts      every check whose run.sh or main.swift names the file
#   Tests/** (the unit tests)        swift test
#   Tests/checks/{common,module}.py, Package.swift, or no match at all
#                                   everything (Tests/gate-full.sh)
# The check names are the same folders run-all.sh takes; a check runs once, however many
# changed files reach it. Written for macOS's bash 3.2.
set -uo pipefail

SILL="$(cd "$(dirname "$0")/.." && pwd)"
W="$(cd "$SILL/../.." && pwd)"
BASE=${BASE:-fork/mac/0.7.0}
START=$SECONDS
failed=0

paths=()
for p in "$@"; do paths+=("$p"); done
if [ ${#paths[@]} -eq 0 ]; then
  if ! git -C "$W" rev-parse --verify --quiet "$BASE" >/dev/null; then
    echo "gate-fast: no $BASE here; pass changed paths (or set BASE)" >&2
    exit 2
  fi
  for p in $(git -C "$W" diff --name-only "$BASE"... ; git -C "$W" ls-files --others --exclude-standard); do
    paths+=("$p")
  done
fi
[ ${#paths[@]} -gt 0 ] || { echo "gate-fast: nothing changed"; exit 0; }

checks=(); swift_test=0; everything=0
note() { echo "gate-fast: $*"; }
add_check() { checks+=("$1"); }

for p in "${paths[@]}"; do
  case "$p" in
    vendor/sill/*) rel=${p#vendor/sill/} ;;
    "$SILL"/*) rel=${p#"$SILL"/} ;;
    *) continue ;;
  esac
  case "$rel" in
    Tests/checks/*/*) add_check "$(echo "$rel" | cut -d/ -f3)" ;;
    Tests/checks/common.sh|Tests/checks/module.py|Package.swift) everything=1 ;;
    Tests/*) swift_test=1 ;;
    Sources/*|iOSClient/*|Scripts/*)
      base=$(basename "$rel")
      found=0
      for f in "$SILL"/Tests/checks/*/run.sh "$SILL"/Tests/checks/*/main.swift; do
        [ -f "$f" ] || continue
        if grep -q -- "$base" "$f"; then add_check "$(basename "$(dirname "$f")")"; found=1; fi
      done
      [ "$found" = 1 ] || everything=1 ;;
  esac
done

if [ "$everything" = 1 ]; then
  echo "gate-fast: a shared change: running the FULL gate"
  exec bash "$SILL/Tests/gate-full.sh"
fi

if [ ${#checks[@]} -gt 0 ]; then
  names=(); for n in $(printf '%s\n' "${checks[@]}" | sort -u); do names+=("$n"); done
  echo "== checks: ${names[*]}"
  bash "$SILL/Tests/checks/run-all.sh" "${names[@]}" || failed=1
fi
if [ "$swift_test" = 1 ]; then
  echo "== swift test"
  ( cd "$SILL" && swift test >/tmp/gate-fast-swift.$$ 2>&1 )
  [ $? = 0 ] || failed=1
  grep -E 'error:|Executed|failed' /tmp/gate-fast-swift.$$ | tail -6; rm -f /tmp/gate-fast-swift.$$
fi

echo "gate-fast: $((SECONDS-START))s, $([ $failed = 0 ] && echo pass || echo FAIL)"
exit $failed
