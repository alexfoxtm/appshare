#!/usr/bin/env bash
# FULL gate: everything, once per landing batch, on the phone checkout. The FAST gate for
# one lane is scripts/gate-fast.sh.
#
#   scripts/gate-full.sh
#
# Runs every JS suite in the gate on both platforms, typecheck, the iOS probes, every
# Android module (mirror, terminal, home, network, LAN) and, when IOS_COMPILE names a
# compile script, the whole-module iOS typecheck (there is none in this repo; the lane
# has its own). Each section is timed; the exit status is 1 when any of them failed.
# DerivedData goes to $OUT (default ~/orca/local-builds/<checkout name>).
set -uo pipefail

MOBILE="$(cd "$(dirname "$0")/.." && pwd)"
W="$(cd "$MOBILE/../.." && pwd)"
VP="$W/node_modules/.bin/vp"
export JAVA_HOME=${APPSHARE_JAVA_HOME:-/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home}
export ANDROID_HOME=${ANDROID_HOME:-$HOME/Library/Android/sdk}
OUT=${OUT:-$HOME/orca/local-builds/$(basename "$W")}
IOS_COMPILE=${IOS_COMPILE:-}
START=$SECONDS
failed=0
T0=$SECONDS
stamp() { echo "== $1 $((SECONDS-T0))s"; }

cd "$MOBILE" || exit 1
if git grep -nE '^(<<<<<<<|>>>>>>>)' -- . ; then echo "CONFLICT MARKERS"; exit 1; fi

for p in android ios; do
  stamp "js $p"
  T=$SECONDS
  T3_MOBILE_TEST_PLATFORM=$p "$VP" test run app.config.test.ts src/features/mirror \
    src/features/connection src/connection src/features/terminal src/features/settings \
    src/features/navigation src/features/send-files src/components src/i18n \
    >/tmp/gate-full-js.$$ 2>&1
  [ $? = 0 ] || failed=1
  grep -E '^ +(Tests|Test Files)|FAIL' /tmp/gate-full-js.$$; rm -f /tmp/gate-full-js.$$
  echo "js-$p $((SECONDS-T))s"
done

stamp types; T=$SECONDS
"$VP" run typecheck >/tmp/gate-full-types.$$ 2>&1
[ $? = 0 ] || failed=1
grep -E 'error|Found' /tmp/gate-full-types.$$ | head; rm -f /tmp/gate-full-types.$$
echo "types $((SECONDS-T))s"

stamp "ios probes"; T=$SECONDS
bash modules/appshare-mirror/tests/run-probes.sh >/tmp/gate-full-probes.$$ 2>&1
[ $? = 0 ] || failed=1
grep -E 'PASS|FAIL|SKIP|error:' /tmp/gate-full-probes.$$; rm -f /tmp/gate-full-probes.$$
echo "ios-probes $((SECONDS-T))s"

if [ -n "$IOS_COMPILE" ]; then
  stamp "ios compile"; T=$SECONDS
  mkdir -p "$OUT"
  W=$W OUT=$OUT bash "$IOS_COMPILE" >/tmp/gate-full-ios.$$ 2>&1
  [ $? = 0 ] || failed=1
  tail -4 /tmp/gate-full-ios.$$; rm -f /tmp/gate-full-ios.$$
  echo "ios-compile $((SECONDS-T))s"
else
  echo "== ios compile skipped (set IOS_COMPILE to a compile script)"
fi

A=$MOBILE/android; cd "$A" || exit 1
stamp "android mirror + terminal"; T=$SECONDS
./gradlew --offline --no-daemon --max-workers=3 :appshare-mirror:testDebugUnitTest --rerun \
  :t3tools-mobile-terminal:testDebugUnitTest --rerun >/tmp/gate-full-gradle1.$$ 2>&1
[ $? = 0 ] || failed=1
grep -E '^e: |FAILED|BUILD|not found' /tmp/gate-full-gradle1.$$; rm -f /tmp/gate-full-gradle1.$$
echo "android-mirror-terminal $((SECONDS-T))s"

stamp "android home + network + lan"; T=$SECONDS
cp settings.gradle settings.gradle.gate; trap 'mv "$A/settings.gradle.gate" "$A/settings.gradle"' EXIT
python3 - settings.gradle <<'P'
import sys
p=sys.argv[1]; s=open(p).read().replace('def homeSelected = false','def homeSelected = true',1)
a=s.index('    def tasks = gradle.startParameter.taskNames'); b=s.index("    include ':appshare-lan'"); open(p,'w').write(s[:a]+s[b:])
P
APPSHARE_NETWORK_LIBS_MODE=required \
  APPSHARE_NETWORK_LIBS="$HOME/Library/Application Support/AppShare/artifacts/network-libs/android" \
  APPSHARE_HOME_PAIRING=1 APPSHARE_HOME_MIRROR=1 \
  ./gradlew --offline --no-daemon --max-workers=3 -PappshareNetworkLibs=required \
  :appshare-home:testDebugUnitTest --rerun :appshare-network:testDebugUnitTest --rerun \
  :appshare-lan:testDebugUnitTest --rerun >/tmp/gate-full-gradle2.$$ 2>&1
[ $? = 0 ] || failed=1
grep -E '^e: |FAILED|BUILD|not found' /tmp/gate-full-gradle2.$$; rm -f /tmp/gate-full-gradle2.$$
echo "android-home-network-lan $((SECONDS-T))s"

echo "gate-full: $((SECONDS-START))s, $([ $failed = 0 ] && echo pass || echo FAIL)"
exit $failed
