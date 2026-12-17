#!/bin/bash
# Shared launch policy for AppShare's Mac deploy. The deploy quits the host at the destination,
# so a destination install must reopen it: --no-launch only applies to a scratch --dest.

# Prints the effective launch flag for a resolved destination.
deploy_launch_flag() {
    local dest="$1" launch="$2"
    if [[ "$dest" == /Applications && "$launch" == 0 ]]; then
        printf 'AppShare Mac deploy: --no-launch does not apply to %s; AppShare is reopened.\n' "$dest" >&2
        launch=1
    fi
    printf '%s\n' "$launch"
}

# Opens the installed app and waits for a live process of this bundle at this path. Fails when
# it does not run, so a deploy that quit the host cannot report success while the app is stopped.
deploy_launch_app() {
    local installed="$1" bundle_id="$2" opener="${3:-/usr/bin/open}" seconds="${4:-10}"
    "$opener" "$installed" || return 1
    /usr/bin/osascript -l JavaScript - "$bundle_id" "$installed" "$seconds" <<'JXA'
ObjC.import('AppKit')
ObjC.bindFunction('getpgid', ['int', ['int']])
// Read process liveness from the kernel. AppKit's terminated flag needs a run loop to update.
function isAlive(pid) {
    return $.getpgid(pid) >= 0
}
function run(argv) {
    const deadline = Date.now() + Number(argv[2]) * 1000
    while (true) {
        const apps = $.NSRunningApplication.runningApplicationsWithBundleIdentifier($(argv[0]))
        for (let i = 0; i < apps.count; i++) {
            const app = apps.objectAtIndex(i)
            const pid = app.processIdentifier
            if (pid <= 0 || !isAlive(pid)) continue
            const bundleURL = app.bundleURL
            if (bundleURL.isNil()) continue
            const resolvedURL = bundleURL.URLByResolvingSymlinksInPath
            if (resolvedURL.isNil()) continue
            const path = resolvedURL.path
            if (!path.isNil() && ObjC.unwrap(path) === argv[1]) return
        }
        if (Date.now() >= deadline) throw Error('AppShare is not running at ' + argv[1])
        delay(0.2)
    }
}
JXA
}
