#!/bin/bash
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$here/mac-signing.sh"
dest=/Applications
app=
quit=1
launch=1
fail() { printf 'AppShare Mac deploy: %s\n' "$*" >&2; exit 1; }
usage() { fail "usage: $0 [--dest DIR] [--no-quit] [--no-launch] [APP]"; }
while [[ $# -gt 0 ]]; do
    case "$1" in
        --dest) [[ $# -ge 2 && -n "$2" ]] || usage; dest="$2"; shift ;;
        --no-quit) quit=0 ;;
        --no-launch) launch=0 ;;
        -*) usage ;;
        *) [[ -z "$app" ]] || usage; app="$1" ;;
    esac
    shift
done
if [[ -z "$app" ]]; then app="$("$here/build-mac-app.sh")"; fi
"$here/check-mac-signature.sh" "$app"

mkdir -p "$dest"
dest="$(cd "$dest" && pwd -P)"
installed="$dest/AppShare.app"
lock="$dest/.AppShare-deploy"
mkdir "$lock" || fail "Could not lock $dest for deployment."
staged="$lock/AppShare.app"
discard=1
cleanup() {
    if [[ "$discard" == 1 ]]; then
        rm -rf "$staged"
        rmdir "$lock"
    else
        printf 'AppShare Mac deploy: preserved the deployment copy in %s\n' "$lock" >&2
    fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
[[ ! -L "$installed" && ( ! -e "$installed" || -d "$installed" ) ]] ||
    fail "Expected a bundle directory or an unused path at $installed."

/usr/bin/ditto "$app" "$staged"
"$here/check-mac-signature.sh" "$staged"

if [[ "$quit" == 1 ]]; then
    # Select only the running app at the destination; it may still have the old ad hoc signature.
    /usr/bin/osascript -l JavaScript - "$mac_bundle_id" "$installed" <<'JXA'
ObjC.import('AppKit')
function run(argv) {
    const apps = $.NSRunningApplication.runningApplicationsWithBundleIdentifier($(argv[0]))
    const matches = []
    for (let i = 0; i < apps.count; i++) {
        const app = apps.objectAtIndex(i)
        if (app.terminated || !app.bundleURL) continue
        if (ObjC.unwrap(app.bundleURL.URLByResolvingSymlinksInPath.path) === argv[1]) {
            matches.push(app)
            app.terminate
        }
    }
    function waitForExit(seconds) {
        const deadline = Date.now() + seconds * 1000
        while (matches.some(app => !app.terminated)) {
            if (Date.now() >= deadline) return false
            delay(0.2)
        }
        return true
    }
    if (!waitForExit(10)) {
        for (const app of matches) {
            if (!app.terminated) app.forceTerminate
        }
        if (!waitForExit(5)) throw Error('AppShare did not quit after force termination.')
    }
}
JXA
fi

# Both paths are on the destination volume. Keep the previous bundle at the staged path.
swap_bundles() {
    python3 - "$1" "$2" <<'PY'
import ctypes
import os
import sys

rename = ctypes.CDLL(None, use_errno=True).renamex_np
rename.argtypes = (ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint)
rename.restype = ctypes.c_int
if rename(os.fsencode(sys.argv[1]), os.fsencode(sys.argv[2]), 0x00000002):  # RENAME_SWAP
    status = ctypes.get_errno()
    raise OSError(status, os.strerror(status))
PY
}
had_previous=0
discard=0
if [[ -d "$installed" ]]; then
    had_previous=1
    swap_bundles "$staged" "$installed"
else
    mv "$staged" "$installed"
fi
if ! "$here/check-mac-signature.sh" "$installed"; then
    if [[ "$had_previous" == 1 ]]; then
        swap_bundles "$staged" "$installed" || fail 'Installed signature check failed and rollback failed.'
    else
        mv "$installed" "$staged" || fail 'Installed signature check failed and the rejected bundle could not be moved back.'
    fi
    discard=1
    fail 'Installed signature check failed. Deployment was rolled back.'
fi
discard=1
if [[ "$launch" == 1 ]]; then /usr/bin/open "$installed"; fi
printf '%s\n' "$installed"
