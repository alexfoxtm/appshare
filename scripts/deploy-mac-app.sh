#!/bin/bash
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$here/mac-signing.sh"
# shellcheck source=scripts/build-output.sh
source "$here/build-output.sh"
# shellcheck source=scripts/deploy-mac-launch.sh
source "$here/deploy-mac-launch.sh"
dest=/Applications
app=
quit=1
launch=1
host_only=0
force_quit=0
fail() { printf 'AppShare Mac deploy: %s\n' "$*" >&2; exit 1; }
usage() { fail "usage: $0 [--dest DIR] [--no-quit] [--force-quit] [--no-launch] [--host-only] [APP]"; }
while [[ $# -gt 0 ]]; do
    case "$1" in
        --dest) [[ $# -ge 2 && -n "$2" ]] || usage; dest="$2"; shift ;;
        --no-quit) quit=0 ;;
        --no-launch) launch=0 ;;
        --host-only) host_only=1 ;;
        --force-quit) force_quit=1 ;;
        -*) usage ;;
        *) [[ -z "$app" ]] || usage; app="$1" ;;
    esac
    shift
done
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
    build_output_cleanup
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
if [[ -z "$app" ]]; then
    app="$("$here/build-mac-app.sh")"
fi
"$here/check-mac-signature.sh" "$app"

# The unsigned iPad app Settings › iPhone & iPad installs, stored outside AppShare.app before the
# installed app is replaced (a no-op when the iOS inputs did not change). A failure stops the deploy.
[[ "$host_only" == 1 ]] || "$here/stage-ipad-app.sh" ||
    fail "Staging the iPad app failed (scripts/stage-ipad-app.sh); the installed AppShare.app was not replaced."

mkdir -p "$dest"
dest="$(cd "$dest" && pwd -P)"
# The real install destination always reopens AppShare, whatever the caller passed.
launch="$(deploy_launch_flag "$dest" "$launch")"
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
    /usr/bin/osascript -l JavaScript - "$mac_bundle_id" "$installed" "$force_quit" <<'JXA'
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
    if (argv[2] !== "1") throw Error("AppShare did not quit gracefully; no force quit attempted.")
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
if [[ -d "$installed" ]]; then
    had_previous=1
    # Retain a receipt-verified copy of the installed bundle before the swap. A
    # retention failure must leave the installed app in place, not in the lock.
    prior_build="$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$installed/Contents/Info.plist")" ||
        fail "Unable to read the installed build number."
    compare_backup() {
        local candidate="$1" number="$2" before after
        before="$(/usr/bin/python3 "$here/build-output-receipt.py" "$installed" "$here/.." rollback-candidate "$number")" &&
            after="$(/usr/bin/python3 "$here/build-output-receipt.py" "$candidate" "$here/.." rollback-candidate "$number")" &&
            [[ "$before" = "$after" ]]
    }
    build_output_begin rollback-candidate || fail "Unable to prepare rollback storage."
    /usr/bin/ditto "$installed" "$build_scratch/AppShare.app" || fail "Unable to stage previous app."
    build_output_publish "$build_scratch/AppShare.app" "$prior_build" compare_backup "$here/.." ||
        fail "Unable to verify retained rollback candidate."
    printf 'AppShare Mac deploy: previous bundle retained at %s\n' "$build_published" >&2
fi
discard=0
if [[ "$had_previous" == 1 ]]; then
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
if [[ "$launch" == 1 ]]; then
    # A plain open never starts a second instance, so the retry is safe when the first is slow.
    deploy_launch_app "$installed" "$mac_bundle_id" || deploy_launch_app "$installed" "$mac_bundle_id" ||
        fail "The new app is installed but AppShare is not running; open $installed by hand."
fi
printf '%s\n' "$installed"
