#!/usr/bin/env bash
# Capture a Perfetto FrameTimeline trace from the Galaxy, streaming to the Mac.
#
# Read-only on the device: this script NEVER injects input (`input tap/swipe/keyevent`),
# NEVER changes settings (`settings put`, `svc`, `cmd`), and NEVER resets counters
# (`dumpsys gfxinfo <pkg> reset` and friends are a human step, see docs). It only
# starts `perfetto` on-device with a text config on stdin and streams the protobuf
# trace back over stdout (`perfetto -o -`), because /data/local/tmp is not writable
# by the perfetto process on this device.
#
# Usage:
#   scripts/galaxy-perfetto.sh --app dev.appshare.android.debug --seconds 20 \
#       --scenario live --run r1
#   scripts/galaxy-perfetto.sh --app io.github.alexfoxtm.twindesk.android --seconds 20
#
# Output: <out-dir>/zoom_<appshort>[_<scenario>[_<run>]]_<timestamp>.pftrace
set -euo pipefail

SERIAL="${SERIAL:-192.168.4.222:5555}"
APP=""
SECONDS_N=20
SCENARIO=""
RUN=""
OUT_DIR="${OUT_DIR:-.}"
CONFIG=""
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() {
  cat <<'EOF'
Usage: galaxy-perfetto.sh --app <pkg> [--seconds N] [--scenario S] [--run R]
                           [--serial S] [--config F] [--out-dir D]

  --app <pkg>    App package the run is for (used for the file name and the
                 analysis hint). Known packages:
                   dev.appshare.android.debug            (AppShare)
                   io.github.alexfoxtm.twindesk.android  (TwinDesk)
  --seconds N    Trace duration in seconds (default: 20).
  --scenario S   Optional scenario tag, e.g. static|live (goes into the file name).
  --run R        Optional run tag, e.g. r1 (goes into the file name).
  --serial S     adb serial (default: 192.168.4.222:5555, or $SERIAL).
  --config F     Perfetto text config (default: scripts/galaxy-perfetto.cfg).
  --out-dir D    Where to write the .pftrace on this Mac (default: cwd, or $OUT_DIR).

The command blocks for the trace duration while streaming to the Mac.
Start pinching ~2 s after it prints "tracing".
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --app) APP="${2:?--app needs a package}"; shift 2 ;;
    --seconds) SECONDS_N="${2:?--seconds needs a number}"; shift 2 ;;
    --scenario) SCENARIO="$2"; shift 2 ;;
    --run) RUN="$2"; shift 2 ;;
    --serial) SERIAL="$2"; shift 2 ;;
    --config) CONFIG="$2"; shift 2 ;;
    --out-dir) OUT_DIR="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "error: unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

[[ -n "$APP" ]] || { echo "error: --app <pkg> is required" >&2; usage >&2; exit 2; }
[[ "$SECONDS_N" =~ ^[0-9]+$ ]] && [[ "$SECONDS_N" -ge 2 ]] \
  || { echo "error: --seconds must be an integer >= 2 (got '$SECONDS_N')" >&2; exit 2; }
[[ -z "$CONFIG" ]] && CONFIG="$SCRIPT_DIR/galaxy-perfetto.cfg"
[[ -f "$CONFIG" ]] || { echo "error: config not found: $CONFIG" >&2; exit 2; }
mkdir -p "$OUT_DIR"

command -v adb >/dev/null || { echo "error: adb not found on PATH" >&2; exit 2; }

# --- preflight (all read-only) -------------------------------------------
if ! adb -s "$SERIAL" get-state >/dev/null 2>&1; then
  echo "error: device '$SERIAL' not reachable (adb -s \"\$SERIAL\" get-state failed)" >&2
  exit 2
fi
PERFETTO_VER="$(adb -s "$SERIAL" shell '/system/bin/perfetto --version' 2>&1 | head -n1)"
echo "device: $SERIAL ($PERFETTO_VER)"
QUERY_OUT="$(adb -s "$SERIAL" shell 'perfetto --query 2>/dev/null')"
if ! grep -q 'android.surfaceflinger.frametimeline' <<<"$QUERY_OUT"; then
  echo "error: android.surfaceflinger.frametimeline not registered on device" >&2
  exit 2
fi
for src in android.surfaceflinger.frametimeline android.surfaceflinger.frame \
           android.surfaceflinger.layers linux.ftrace; do
  grep -q "name: \"$src\"" "$CONFIG" \
    || { echo "error: config $CONFIG is missing data source $src" >&2; exit 2; }
done

# --- file name -------------------------------------------------------------
case "$APP" in
  *appshare*) APP_SHORT="appshare" ;;
  *twindesk*) APP_SHORT="twindesk" ;;
  *) APP_SHORT="$(echo "$APP" | tr -c '[:alnum:]._-' '_')" ;;
esac
STAMP="$(date +%Y%m%d_%H%M%S)"
NAME="zoom_${APP_SHORT}"
[[ -n "$SCENARIO" ]] && NAME="${NAME}_${SCENARIO}"
[[ -n "$RUN" ]] && NAME="${NAME}_${RUN}"
OUT="$OUT_DIR/${NAME}_${STAMP}.pftrace"

# --- temp config with ONLY duration_ms rewritten ---------------------------
TMP_CFG="$(mktemp -t galaxy-perfetto.XXXXXX.cfg)"
trap 'rm -f "$TMP_CFG"' EXIT
DUR_MS=$((SECONDS_N * 1000))
if grep -q '^duration_ms:' "$CONFIG"; then
  sed -E "s/^duration_ms:.*/duration_ms: $DUR_MS/" "$CONFIG" > "$TMP_CFG"
else
  cat "$CONFIG" > "$TMP_CFG"
  echo "duration_ms: $DUR_MS" >> "$TMP_CFG"
fi

echo "app: $APP"
echo "tracing ${SECONDS_N}s -> $OUT  (pinch 4-6x starting ~2 s from now)"
# Stream the trace to the Mac over stdout; nothing is written on-device.
if adb -s "$SERIAL" shell 'perfetto -o - --txt -c -' < "$TMP_CFG" > "$OUT.tmp"; then
  mv "$OUT.tmp" "$OUT"
  echo "done: $OUT ($(wc -c < "$OUT" | tr -d ' ') bytes)"
else
  rc=$?
  rm -f "$OUT.tmp"
  echo "error: capture failed (adb exit $rc); no trace written" >&2
  exit "$rc"
fi
