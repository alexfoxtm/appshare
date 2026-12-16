#!/usr/bin/env bash
# Offline Galaxy reconnect soak runner.
#
# Compiles the real MirrorSession reconnect-owner closure plus harness-owned
# Android/Expo stubs (tests/soak/stubs, never shipped) with the cached Kotlin
# compiler, then runs MirrorReconnectSoakTest: 50 virtual-time Wi-Fi /
# Tailscale-like path loss/restore cycles asserting one live link, a bounded
# attempt budget, no duplicate session/socket, no inherited input, no leaked
# timers, and a manual Stop at a seeded random cycle that ends everything.
#
# Fully offline: resolves everything from the Gradle cache (--offline) and
# refuses to download. Needs the cached Kotlin 2.2.21 compiler, stdlib,
# kotlinx-coroutines 1.10.2 (core + test), junit 4.13.2 and org.json.
set -euo pipefail

module_dir="$(cd "$(dirname "$0")" && pwd)"
soak_dir="$module_dir/soak"

gradle_bin="${GRADLE:-}"
if [[ -z "$gradle_bin" ]]; then
  if command -v gradle >/dev/null 2>&1; then
    gradle_bin="gradle"
  else
    for candidate in "$HOME/.gradle/wrapper/dists"/gradle-*/a*/gradle-*/bin/gradle \
                     "$HOME/.gradle/wrapper/dists"/gradle-*/*/gradle-*/bin/gradle; do
      if [[ -x "$candidate" ]]; then
        gradle_bin="$candidate"
        break
      fi
    done
  fi
fi
if [[ -z "$gradle_bin" ]]; then
  echo "run-soak: no gradle found (set GRADLE= or install the wrapper dist)" >&2
  exit 1
fi

sha="$(git -C "$module_dir" rev-parse HEAD 2>/dev/null || echo unknown)"
echo "run-soak: sha=$sha"
echo "run-soak: gradle=$gradle_bin"

"$gradle_bin" --offline --project-dir "$soak_dir" test "$@"

echo "run-soak: sha=$sha done; exact results in $soak_dir/build/test-results/test and $soak_dir/build/reports/tests/test"
