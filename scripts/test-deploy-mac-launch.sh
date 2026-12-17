#!/bin/bash
# Launch fixture: a deploy to the install destination must reopen AppShare even when the
# caller passed --no-launch, a scratch destination keeps --no-launch, and a launch that
# fails or leaves nothing running fails the deploy instead of reporting success.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
# shellcheck source=scripts/deploy-mac-launch.sh
source "$root/scripts/deploy-mac-launch.sh"
fixture="$(mktemp -d "${TMPDIR:-/tmp}/appshare-launch-test.XXXXXXXX")"
fixture_id="$(stat -f '%d:%i' "$fixture")"
trap '[[ -d "$fixture" && "$(stat -f "%d:%i" "$fixture")" == "$fixture_id" ]] && rm -rf "$fixture"' EXIT
dest="$fixture/Applications"

# The install destination reopens the app, with or without --no-launch.
[[ "$(deploy_launch_flag /Applications 1)" == 1 ]]
[[ "$(deploy_launch_flag /Applications 0 2>"$fixture/notice")" == 1 ]]
grep -q -- '--no-launch does not apply to /Applications' "$fixture/notice"

# A scratch --dest keeps --no-launch, and still launches when asked.
[[ "$(deploy_launch_flag "$dest" 0 2>"$fixture/quiet")" == 0 ]]
[[ ! -s "$fixture/quiet" ]]
[[ "$(deploy_launch_flag "$dest" 1)" == 1 ]]

# open failing is a failed deploy, not a silent stop.
stub="$fixture/open-fails"
printf '#!/bin/bash\nexit 1\n' >"$stub"
chmod +x "$stub"
if deploy_launch_app "$fixture/AppShare.app" dev.appshare.mac "$stub" 0; then
    echo 'FAIL a failing open was reported as a launch' >&2
    exit 1
fi

# open succeeding but leaving the app stopped is a failed deploy too.
stub="$fixture/open-silent"
printf '#!/bin/bash\nexit 0\n' >"$stub"
chmod +x "$stub"
if deploy_launch_app "$fixture/AppShare.app" dev.appshare.mac "$stub" 0 2>"$fixture/silent.err"; then
    echo 'FAIL a launch that left the app stopped was reported as running' >&2
    exit 1
fi

echo 'PASS /Applications reopens AppShare; a scratch destination keeps --no-launch; a failed or stopped launch fails the deploy'
