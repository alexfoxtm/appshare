#!/usr/bin/env bash
# Read-only Galaxy reconnect-log capture for the AppShare Mirror soak.
#
# Records what the phone SAW while the OWNER toggles the network. This script
# toggles nothing: it runs no `svc wifi/data`, no `settings put`, no `am`,
# no keyevents, no app start/stop, and never clears the log buffer (`-c`).
# The only adb verbs used are `devices` (list) and `logcat` (stream read);
# everything else is local file I/O.
#
# Typical session (two people or two hands):
#   1. Start this script on the Mac.
#   2. On the Galaxy (the OWNER side), toggle Wi-Fi off/on, or drop/restore
#      the Tailscale path, once per cycle.
#   3. Ctrl-C this script when done, then run the analysis command it prints.
#
# Usage: soak-galaxy-capture.sh [--out DIR] [--serial SERIAL]
set -euo pipefail

out_dir="soak-capture"
serial="${ANDROID_SERIAL:-}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --out)
      out_dir="$2"
      shift 2
      ;;
    --serial)
      serial="$2"
      shift 2
      ;;
    -h|--help)
      sed -n '2,20p' "$0"
      exit 0
      ;;
    *)
      echo "soak-galaxy-capture: unknown argument: $1" >&2
      exit 2
      ;;
  esac
done

if ! command -v adb >/dev/null 2>&1; then
  echo "soak-galaxy-capture: adb not found on PATH" >&2
  exit 1
fi

adb_args=()
if [[ -n "$serial" ]]; then
  adb_args+=(-s "$serial")
fi

if ! adb "${adb_args[@]}" get-state >/dev/null 2>&1; then
  echo "soak-galaxy-capture: no device (adb devices -l for the list)" >&2
  adb devices -l >&2 || true
  exit 1
fi

mkdir -p "$out_dir"
stamp="$(date -u +%Y%m%dT%H%M%SZ)"
file="$out_dir/galaxy-reconnect-$stamp.log"

# Tags the mirror module actually logs: AppShareMirror (view/session),
# AppShareHevc (decoder), plus the JS bridge where onConnectionStateChanged
# (phase reconnecting/connected/closed, attempt N, reasons networkLost /
# userDisconnected / refused) is delivered. Everything else is silenced so a
# long soak stays a small file.
echo "soak-galaxy-capture: recording to $file"
echo "soak-galaxy-capture: toggle Wi-Fi / Tailscale on the Galaxy now; Ctrl-C to stop."
trap 'echo; echo "soak-galaxy-capture: stopped. Analyze with: tests/soak-galaxy-analyze.sh '"$file"'"' INT TERM
adb "${adb_args[@]}" logcat -v threadtime \
  AppShareMirror:V AppShareHevc:V ReactNativeJS:V '*:S' >"$file"
