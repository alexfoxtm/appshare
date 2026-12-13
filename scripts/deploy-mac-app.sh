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
build_dir=
lock=
discard=1
cleanup() {
    if [[ -n "$lock" ]]; then
        if [[ "$discard" == 1 ]]; then
            rm -rf "$lock/AppShare.app"
            rmdir "$lock"
        else
            printf 'AppShare Mac deploy: preserved the deployment copy in %s\n' "$lock" >&2
        fi
    fi
    if [[ -n "$build_dir" ]]; then rm -rf "$build_dir"; fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
if [[ -z "$app" ]]; then
    app="$("$here/build-mac-app.sh")"
    if [[ "$app" == "$HOME/orca/tmp"/appshare-mac-build.??????/AppShare.app ]]; then
        build_dir="${app%/AppShare.app}"
    fi
fi
"$here/check-mac-signature.sh" "$app"

# The unsigned iPad app Settings › iPhone & iPad installs, stored outside AppShare.app before the
# installed app is replaced (a no-op when the iOS inputs did not change). A failure stops the deploy.
"$here/stage-ipad-app.sh" ||
    fail "Staging the iPad app failed (scripts/stage-ipad-app.sh); the installed AppShare.app was not replaced."

mkdir -p "$dest"
dest="$(cd "$dest" && pwd -P)"
installed="$dest/AppShare.app"
lock_path="$dest/.AppShare-deploy"
mkdir "$lock_path" || fail "Could not lock $dest for deployment."
lock="$lock_path"
staged="$lock/AppShare.app"
[[ ! -L "$installed" && ( ! -e "$installed" || -d "$installed" ) ]] ||
    fail "Expected a bundle directory or an unused path at $installed."

/usr/bin/ditto "$app" "$staged"
"$here/check-mac-signature.sh" "$staged"

if [[ "$quit" == 1 ]]; then
    # Select only the running app at the destination; it may still have the old ad hoc signature.
    /usr/bin/osascript -l JavaScript - "$mac_bundle_id" "$installed" <<'JXA'
ObjC.import('AppKit')
ObjC.bindFunction('getpgid', ['int', ['int']])
// Read process liveness from the kernel. AppKit's terminated flag needs a run loop to update.
function isAlive(pid) {
    return $.getpgid(pid) >= 0
}
function run(argv) {
    const apps = $.NSRunningApplication.runningApplicationsWithBundleIdentifier($(argv[0]))
    const matches = []
    for (let i = 0; i < apps.count; i++) {
        const app = apps.objectAtIndex(i)
        const pid = app.processIdentifier
        if (pid <= 0 || !isAlive(pid)) continue
        const bundleURL = app.bundleURL
        if (bundleURL.isNil()) continue
        const resolvedURL = bundleURL.URLByResolvingSymlinksInPath
        if (resolvedURL.isNil()) continue
        const path = resolvedURL.path
        if (!path.isNil() && ObjC.unwrap(path) === argv[1]) {
            matches.push({app, pid})
            app.terminate
        }
    }
    function waitForExit(targets, seconds) {
        const deadline = Date.now() + seconds * 1000
        while (targets.some(({pid}) => isAlive(pid))) {
            if (Date.now() >= deadline) return false
            delay(0.2)
        }
        return true
    }
    if (waitForExit(matches, 10)) return
    const forced = []
    for (const match of matches) {
        const {app, pid} = match
        if (!isAlive(pid)) continue
        const current = $.NSRunningApplication.runningApplicationWithProcessIdentifier(pid)
        if (!current.isNil() && current.isEqual(app) && current.forceTerminate) {
            forced.push(match)
        }
    }
    if (!waitForExit(forced, 5)) throw Error('AppShare did not quit after force termination.')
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
