#!/bin/bash
# Run the recorded Mac-to-Galaxy picker regression with local Swift and Android toolchains.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
sill="$(cd "$here/../../.." && pwd)"
export APPSHARE_RECORDED_PICKER_OFFER="$sill/.build/checks/running-apps/galaxy-offer.json"
"$here/run.sh"
cd "$sill/../sill-android"
./gradlew --offline --build-cache :app:testDebugUnitTest --rerun \
    --tests 'sill.android.PickerCardBoardTest.recordedMacAppsStayChoosableOnGalaxy'
