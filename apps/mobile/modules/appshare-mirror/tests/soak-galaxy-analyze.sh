#!/usr/bin/env bash
# Read-only analysis for a Galaxy reconnect-log capture.
#
# Reads one capture file (see soak-galaxy-capture.sh) and summarizes the
# reconnect story it tells: reconnect phases, attempt numbers, terminal
# reasons, and anything that looks like a budget violation. Prints a PASS /
# FLAG verdict per check. Reads the file only; changes nothing.
#
# Device logs show EVENTS (phases, attempts, reasons), not sockets: they can
# prove the attempt budget and the terminal reason, but one-live-link /
# no-duplicate-socket / no-leaked-timer are asserted by the JVM soak
# (MirrorReconnectSoakTest), which owns the fake transport.
#
# Usage: soak-galaxy-analyze.sh <capture.log>
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "usage: soak-galaxy-analyze.sh <capture.log>" >&2
  exit 2
fi
file="$1"
if [[ ! -f "$file" ]]; then
  echo "soak-galaxy-analyze: not a file: $file" >&2
  exit 2
fi

total="$(wc -l <"$file" | tr -d ' ')"
echo "capture: $file ($total lines)"

section() { printf '\n== %s ==\n' "$1"; }

section "reconnect phases"
for token in reconnecting connected networkLost userDisconnected refused metered; do
  count="$(grep -ci "$token" "$file" || true)"
  printf '%-16s %s\n' "$token" "$count"
done

section "attempt numbers seen (policy budget is 5)"
attempts="$(grep -oiE 'attempt[^0-9]*[0-9]+' "$file" | grep -oE '[0-9]+' | sort -n | uniq -c || true)"
if [[ -z "$attempts" ]]; then
  echo "(no attempt lines in this capture)"
else
  echo "$attempts"
  max_attempt="$(grep -oiE 'attempt[^0-9]*[0-9]+' "$file" | grep -oE '[0-9]+' | sort -n | tail -1)"
  if [[ "$max_attempt" -gt 5 ]]; then
    echo "FLAG: attempt $max_attempt exceeds the 5-attempt policy budget"
  else
    echo "PASS: max attempt $max_attempt within budget"
  fi
fi

section "terminal reasons"
grep -iE 'userDisconnected|networkLost|refused' "$file" | tail -5 || echo "(none)"

section "first / last reconnect lines (soak window)"
grep -i 'reconnect' "$file" | head -3 || echo "(none)"
echo "..."
grep -i 'reconnect' "$file" | tail -3 || echo "(none)"

section "verdict"
if grep -qiE 'attempt[^0-9]*(6|7|8|9|[0-9]{2,})' "$file"; then
  echo "FLAG: attempt beyond budget (see above)"
else
  echo "PASS: no attempt beyond the 5-attempt budget in this capture"
fi
