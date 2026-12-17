#!/bin/bash
# KeychainIdentityStore, HostIdentityStartup and RequirePairingValue: only an absent item takes the create path,
# blocked and failed lookups keep their OSStatus, a stalled startup read releases the main actor and the retry
# recovers the same identity, and a timed child process checks ACL-protected lookup and TLS signing in a
# disposable file-based keychain.
#   Tests/checks/keychain-startup/run.sh             compile and run the check
#   Tests/checks/keychain-startup/run.sh --mutants   one-line mutants of the keychain files; each must fail it
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
if [ "${1:-}" = "--mutants" ]; then run_mutants python3 "$here/mutants.py" "$root"; exit; fi
mkdir -p "$HOME/orca/tmp"
stage="$(mktemp -d "$HOME/orca/tmp/appshare-keychain-check.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
export TMPDIR="$stage"
export APPSHARE_KEYCHAIN_FIXTURE="$stage/fixture.keychain"
python3 - "$here" "$root" "$out/check" <<'PY'
import os
import shlex
import subprocess
import sys

here, root, exe = sys.argv[1:]
security = '/usr/bin/security'
list_args = [security, 'list-keychains', '-d', 'user']
before = subprocess.check_output(list_args, text=True)
try:
    result = subprocess.run([sys.executable, here + '/../module.py', 'keychain-startup', root, exe])
finally:
    try:
        keychain = os.environ['APPSHARE_KEYCHAIN_FIXTURE']
        for path in (keychain, keychain + '-db'):
            if os.path.isfile(path):
                subprocess.run([security, 'delete-keychain', path], check=True)
    finally:
        if subprocess.check_output(list_args, text=True) != before:
            subprocess.run(list_args + ['-s'] + shlex.split(before), check=True)
        if subprocess.check_output(list_args, text=True) != before:
            sys.exit('keychain-startup: user keychain search list was not restored')
sys.exit(result.returncode)
PY
