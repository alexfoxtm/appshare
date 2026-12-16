#!/usr/bin/env bash
# FAST gate: only what your changed paths affect, for one lane. Target under 2 minutes.
# FULL gate, once per landing batch: scripts/gate-full.sh.
#
#   scripts/gate-fast.sh [path ...]
#
# With no paths it takes the branch's changes against $BASE (default fork/0.7.0), plus
# uncommitted and untracked files. Each path picks its suite:
#   apps/mobile/src/features/<area>/**            that area's vitest files
#   apps/mobile/src/{connection,components,i18n}  that folder's vitest files
#   apps/mobile/modules/appshare-mirror/**        its JS tests, :appshare-mirror, and the
#                                                probes whose source closure names an iOS file
#   apps/mobile/modules/<module>/**               that Android module's unit tests
#   apps/mobile/android-libraries/appshare-lan/** :appshare-lan's unit tests
#   any TypeScript                               typecheck
# JS runs on $T3_MOBILE_TEST_PLATFORM (default android); set it to ios for the other pass.
# Written for macOS's bash 3.2: no mapfile, no associative arrays.
set -uo pipefail

MOBILE="$(cd "$(dirname "$0")/.." && pwd)"
W="$(cd "$MOBILE/../.." && pwd)"
VP="$W/node_modules/.bin/vp"
export JAVA_HOME=${APPSHARE_JAVA_HOME:-/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home}
export ANDROID_HOME=${ANDROID_HOME:-$HOME/Library/Android/sdk}
PLATFORM=${T3_MOBILE_TEST_PLATFORM:-android}
BASE=${BASE:-fork/0.7.0}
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

js=(); gradle=(); probes=()
types=0
note() { echo "gate-fast: $*"; }
uniq() { printf '%s\n' "$@" | sort -u; }

add_probes_for() { # $1 = changed file, relative to apps/mobile
  local file=$1 base found=0 p
  base=$(basename "$file")
  for p in $(
    bash "$MOBILE/modules/appshare-mirror/tests/run-probes.sh" --sources 2>/dev/null |
      awk -v want="/apps/mobile/modules/appshare-mirror/ios/$base" '
        /^[A-Za-z0-9_]+Probe:$/ { name=$0; sub(/:$/, "", name); next }
        index($0, want) == length($0) - length(want) + 1 { print name }' | sort -u); do
    probes+=("$p"); found=1
  done
  [ "$found" = 1 ] || note "no probe names $file; the FULL gate covers it"
}

for p in "${paths[@]}"; do
  case "$p" in
    apps/mobile/*) p=${p#apps/mobile/} ;;
    *) continue ;;
  esac
  case "$p" in
    app.config.test.ts) js+=("app.config.test.ts") ;;
    src/features/*/*)
      area=$(echo "$p" | cut -d/ -f3)
      case "$area" in
        mirror|connection|terminal|settings|navigation|send-files) js+=("src/features/$area") ;;
        *) note "$area is not in the gate" ;;
      esac ;;
    src/connection/*) js+=("src/connection") ;;
    src/components/*) js+=("src/components") ;;
    src/i18n/*) js+=("src/i18n") ;;
    modules/appshare-mirror/src/*) js+=("modules/appshare-mirror/src") ;;
    modules/appshare-mirror/ios/*) add_probes_for "$p" ;;
    modules/appshare-mirror/*) gradle+=(":appshare-mirror:testDebugUnitTest") ;;
    modules/t3-terminal/*) gradle+=(":t3tools-mobile-terminal:testDebugUnitTest") ;;
    modules/appshare-home/*) gradle+=(":appshare-home:testDebugUnitTest") ;;
    modules/appshare-network/*) gradle+=(":appshare-network:testDebugUnitTest") ;;
    android-libraries/appshare-lan/*) gradle+=(":appshare-lan:testDebugUnitTest") ;;
    modules/*) note "$(echo "$p" | cut -d/ -f2) is not in the gate" ;;
  esac
  case "$p" in *.ts|*.tsx|*.js|*.jsx) types=1 ;; esac
done

if [ ${#js[@]} -gt 0 ]; then
  js=($(uniq "${js[@]}"))
  echo "== js ($PLATFORM): ${js[*]}"
  ( cd "$MOBILE" && T3_MOBILE_TEST_PLATFORM=$PLATFORM "$VP" test run "${js[@]}" >/tmp/gate-fast-js.$$ 2>&1 )
  [ $? = 0 ] || failed=1
  grep -E '^ +(Tests|Test Files)|FAIL' /tmp/gate-fast-js.$$; rm -f /tmp/gate-fast-js.$$
fi
if [ "$types" = 1 ]; then
  echo "== types"
  ( cd "$MOBILE" && "$VP" run typecheck >/tmp/gate-fast-types.$$ 2>&1 )
  [ $? = 0 ] || failed=1
  grep -E 'error|Found' /tmp/gate-fast-types.$$ | head; rm -f /tmp/gate-fast-types.$$
fi
if [ ${#probes[@]} -gt 0 ]; then
  probes=($(uniq "${probes[@]}"))
  echo "== ios probes: ${probes[*]}"
  args=(); for n in "${probes[@]}"; do args+=(--probe "$n"); done
  ( cd "$MOBILE" && bash modules/appshare-mirror/tests/run-probes.sh "${args[@]}" >/tmp/gate-fast-probes.$$ 2>&1 )
  [ $? = 0 ] || failed=1
  grep -E 'PASS|FAIL|SKIP|error:' /tmp/gate-fast-probes.$$; rm -f /tmp/gate-fast-probes.$$
fi
if [ ${#gradle[@]} -gt 0 ]; then
  gradle=($(uniq "${gradle[@]}"))
  echo "== android: ${gradle[*]}"
  A=$MOBILE/android
  plain=(); homed=()
  for t in "${gradle[@]}"; do
    case "$t" in
      :appshare-home:*|:appshare-network:*|:appshare-lan:*) homed+=("$t" --rerun) ;;
      *) plain+=("$t" --rerun) ;;
    esac
  done
  if [ ${#plain[@]} -gt 0 ]; then
    ( cd "$A" && ./gradlew --offline --no-daemon --max-workers=3 "${plain[@]}" >/tmp/gate-fast-gradle1.$$ 2>&1 )
    [ $? = 0 ] || failed=1
    grep -E '^e: |FAILED|BUILD|not found' /tmp/gate-fast-gradle1.$$; rm -f /tmp/gate-fast-gradle1.$$
  fi
  if [ ${#homed[@]} -gt 0 ]; then
    cp "$A/settings.gradle" "$A/settings.gradle.gate"; trap 'mv "$A/settings.gradle.gate" "$A/settings.gradle"' EXIT
    python3 - "$A/settings.gradle" <<'P'
import sys
p=sys.argv[1]; s=open(p).read().replace('def homeSelected = false','def homeSelected = true',1)
a=s.index('    def tasks = gradle.startParameter.taskNames'); b=s.index("    include ':appshare-lan'"); open(p,'w').write(s[:a]+s[b:])
P
    ( cd "$A" && APPSHARE_NETWORK_LIBS_MODE=required \
        APPSHARE_NETWORK_LIBS="$HOME/Library/Application Support/AppShare/artifacts/network-libs/android" \
        APPSHARE_HOME_PAIRING=1 APPSHARE_HOME_MIRROR=1 \
        ./gradlew --offline --no-daemon --max-workers=3 -PappshareNetworkLibs=required "${homed[@]}" \
        >/tmp/gate-fast-gradle2.$$ 2>&1 )
    [ $? = 0 ] || failed=1
    grep -E '^e: |FAILED|BUILD|not found' /tmp/gate-fast-gradle2.$$; rm -f /tmp/gate-fast-gradle2.$$
  fi
fi

echo "gate-fast: $((SECONDS-START))s, $([ $failed = 0 ] && echo pass || echo FAIL)"
exit $failed
