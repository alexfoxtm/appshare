#!/usr/bin/env bash
# FULL gate for the Mac, once per landing batch: every check (3 at a time), the menu-bar
# build and the unit tests. The FAST gate for one lane is Tests/gate-fast.sh.
#
#   Tests/gate-full.sh [result dir]
#
# The default result dir is .build/gate-full: one log per check and all.txt with
# "ok <name>" / "FAIL <name>" lines. A check already marked ok there is not run again
# (delete all.txt for a fresh run). Exit status is 1 when any check, the build or the
# tests failed.
set -uo pipefail

SILL="$(cd "$(dirname "$0")/.." && pwd)"
OUTD=${1:-$SILL/.build/gate-full}
START=$SECONDS
mkdir -p "$OUTD"; touch "$OUTD/all.txt"
cd "$SILL" || exit 1

one() {
  n=$1
  if timeout 1200 bash "Tests/checks/$n/run.sh" > "$OUTD/$n.log" 2>&1 </dev/null; then
    echo "ok $n"
  else
    echo "FAIL $n rc=$?"
  fi >> "$OUTD/all.txt"
}
export -f one
export OUTD

for d in Tests/checks/*/; do
  n=$(basename "$d")
  [ -f "$d/run.sh" ] && ! grep -q "^ok $n$" "$OUTD/all.txt" && echo "$n"
done > "$OUTD/todo.txt"
xargs -P3 -I{} bash -c 'one {}' < "$OUTD/todo.txt"
echo "checks: $(grep -c ^ok "$OUTD/all.txt") ok in $((SECONDS-START))s"; grep ^FAIL "$OUTD/all.txt"
failed=$(grep -c ^FAIL "$OUTD/all.txt")

echo "== build"
swift build --product SillMenuBar > "$OUTD/build.log" 2>&1
[ $? = 0 ] || failed=$((failed+1))
grep -E 'error:|Build complete' "$OUTD/build.log" | tail -3

echo "== swift test"
swift test > "$OUTD/swift-test.log" 2>&1
[ $? = 0 ] || failed=$((failed+1))
grep -E 'error:|Executed|failed' "$OUTD/swift-test.log" | tail -12

echo "gate-full: $((SECONDS-START))s, $([ "$failed" = 0 ] && echo pass || echo "$failed FAIL")"
exit $([ "$failed" = 0 ] && echo 0 || echo 1)
