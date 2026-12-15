#!/bin/bash
# Read-only Galaxy pinch capture: before/after framestats and AppShareMirror logcat.
#
# Only reads run on the device: dumpsys, logcat -d, getprop, settings get, date.
# It never resets gfxinfo stats, never clears logcat and never injects input;
# the pinch is a human gesture between the two snapshots.
set -euo pipefail

usage() {
    cat <<'EOF'
Usage: pinch-capture.sh -s SERIAL [-p PACKAGE] [-o OUT_ROOT] [-l LABEL]

Captures, around a human pinch and without changing device state:
  dumpsys gfxinfo <pkg> framestats              before / after
  dumpsys gfxinfo <pkg>                         before / after (summary)
  dumpsys SurfaceFlinger --latency              before / after
  logcat -d -v threadtime -s AppShareMirror:I   before / after

Each run writes one timestamped directory under OUT_ROOT with
framestats-{before,after}.txt, gfxinfo-{before,after}.txt,
surfaceflinger-latency-{before,after}.txt, logcat-{before,after}.txt and
capture-meta.txt. Score it with scripts/pinch-analyze.py.

Options:
  -s SERIAL   adb serial from `adb devices -l` (required)
  -p PACKAGE  app package (default dev.appshare.android.debug)
  -o OUT_ROOT output root (default $HOME/orca/tmp/appshare-pinch-captures)
  -l LABEL    suffix for the capture directory (e.g. galaxy)
  -h          this help
EOF
}

die() {
    printf 'pinch-capture: %s\n' "$*" >&2
    exit 2
}

note() {
    printf '%s\n' "$*"
}

serial=""
package="dev.appshare.android.debug"
out_root="${PINCH_OUT_ROOT:-$HOME/orca/tmp/appshare-pinch-captures}"
label=""

while getopts "hs:p:o:l:" opt; do
    case "$opt" in
        h) usage; exit 0 ;;
        s) serial="$OPTARG" ;;
        p) package="$OPTARG" ;;
        o) out_root="$OPTARG" ;;
        l) label="$OPTARG" ;;
        *) usage >&2; exit 2 ;;
    esac
done
shift $((OPTIND - 1))
[[ $# -eq 0 ]] || die "unexpected arguments: $*"
[[ -n "$serial" ]] || die "-s SERIAL is required (see adb devices -l)"
command -v adb >/dev/null || die "adb not found in PATH"

adbs() {
    # </dev/null: adb shell forwards stdin to the device and would eat the
    # Enter presses meant for the prompts below.
    adb -s "$serial" "$@" </dev/null
}

trim() {
    tr -d '\r' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//'
}

state="$(adbs get-state 2>/dev/null || true)"
[[ "$state" == "device" ]] || die "no device at $serial (adb get-state: ${state:-none})"
package_path="$(adbs shell pm path "$package" || true)"
[[ "$package_path" == package:* ]] || die "package $package is not installed on $serial"

model="$(adbs shell getprop ro.product.model | trim)"
release="$(adbs shell getprop ro.build.version.release | trim)"
version="$(adbs shell dumpsys package "$package" |
    grep -o 'versionCode=[0-9]*' | head -1 | cut -d= -f2)"
stamp="$(date -u +%Y%m%dT%H%M%SZ)"
dir="$out_root/$stamp${label:+-$label}"
if [[ -e "$dir" ]]; then
    dir="$dir-$$"
fi
mkdir -p "$dir"

{
    printf '# written by scripts/pinch-capture.sh; read-only capture\n'
    printf 'captured_at_utc=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    printf 'serial=%s\n' "$serial"
    printf 'package=%s\n' "$package"
    printf 'app_version_code=%s\n' "${version:-unknown}"
    printf 'device_model=%s\n' "${model:-unknown}"
    printf 'android_release=%s\n' "${release:-unknown}"
    printf 'peak_refresh_rate=%s\n' "$(adbs shell settings get system peak_refresh_rate | trim)"
    printf 'min_refresh_rate=%s\n' "$(adbs shell settings get system min_refresh_rate | trim)"
} >"$dir/capture-meta.txt"

snapshot() { # $1 = before | after
    local phase="$1"
    # framestats first: it is the bounded ring buffer and the evidence that
    # decays fastest after the gesture.
    adbs shell dumpsys gfxinfo "$package" framestats >"$dir/framestats-$phase.txt"
    adbs logcat -d -v threadtime -s AppShareMirror:I >"$dir/logcat-$phase.txt"
    adbs shell dumpsys gfxinfo "$package" >"$dir/gfxinfo-$phase.txt"
    adbs shell dumpsys SurfaceFlinger --latency >"$dir/surfaceflinger-latency-$phase.txt"
    printf 'device_now_%s=%s\n' "$phase" "$(adbs shell "date '+%m-%d %H:%M:%S'" | trim)" \
        >>"$dir/capture-meta.txt"
}

cat <<EOF
Capture for $package on $serial ($model, Android $release)
into $dir

Prepare the device first:
  - the mirror is connected and the picture is visible (live, not a fallback)
  - two fingers can pinch on the picture; nothing else animates
  - the Galaxy is at its highest motion smoothness setting, battery saver off
  - do not touch the Mac during the capture
EOF

read -r -p 'Press Enter to capture the BEFORE state (read-only)... ' _ || die "no terminal input"
snapshot before
note "before captured."

cat <<'EOF'

Now pinch, keeping the midpoint roughly fixed:
  1. two fingers on the picture, 2-3 cm apart
  2. spread to about twice the spacing over ~1 s, pause ~0.3 s, close back over ~1 s
  3. repeat 4-6 times without lifting, then lift
EOF

read -r -p 'Press Enter immediately after lifting your fingers... ' _ || die "no terminal input"
snapshot after

note ""
note "capture written to $dir"
note "analyze it with: scripts/pinch-analyze.py '$dir'"
