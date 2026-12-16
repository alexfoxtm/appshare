set -eu
source .mac363/env.sh
cd "$area/base/vendor/sill"
if "$area/work/vendor/sill/.build/checks/scoped-audio/check" > "$area/logs/red-scoped-audio.log" 2>&1; then exit 2; else [[ $? == 1 ]]; fi
grep '^FAIL ' "$area/logs/red-scoped-audio.log"
for variant in base earlyAX earlyDestroy noMicFence noRevoke; do
    if python3 "$area/probe.py" "$variant" > "$area/logs/probe-$variant.log" 2>&1; then exit 3; else [[ $? == 1 ]]; fi
    echo "$variant"
    grep '^FAIL ' "$area/logs/probe-$variant.log"
done
