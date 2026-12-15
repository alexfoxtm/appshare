#!/bin/bash
# Print the path of a private, disposable export; do not compile or sign.
set -euo pipefail
umask 077
root="$(cd "$(dirname "$0")/.." && pwd -P)"
if [[ "$#" != 1 || ! "$1" =~ ^[0-9a-f]{40}$ ]]; then
    printf 'Usage: %s FULL_REVIEWED_COMMIT_SHA\n' "${0##*/}" >&2
    exit 2
fi
rev="$1"
export GIT_NO_LAZY_FETCH=1 GIT_NO_REPLACE_OBJECTS=1 GIT_TERMINAL_PROMPT=0
git() { /usr/bin/git --no-optional-locks -C "$root" "$@"; }
[[ "$(git rev-parse "$rev^{commit}")" == "$rev" ]]
git show "$rev:apps/mobile/package.json" >/dev/null
git show "$rev:pnpm-lock.yaml" >/dev/null
root_tmp="$(cd "${TMPDIR:-/tmp}" && pwd -P)"
scratch="$(mktemp -d "$root_tmp/appshare-home.XXXXXXXX")"
identity="$(stat -f '%d:%i' "$scratch")"
done_ok=0
cleanup() {
    if [[ "$done_ok" == 0 && ! -L "$scratch" && -d "$scratch" &&
          "$(stat -f '%d:%i' "$scratch")" == "$identity" ]]; then
        rm -rf "$scratch"
    fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
mkdir "$scratch/source"
# The local 333 qualification uses the same exclusion for reference repos.
git archive --format=tar "$rev" -- . ':(exclude).repos' | /usr/bin/tar -xf - -C "$scratch/source"
printf '%s\n' "$rev" >"$scratch/source.commit"
git rev-parse "$rev^{tree}" >"$scratch/source.tree"
cp "$scratch/source/pnpm-lock.yaml" "$scratch/source.lock"
done_ok=1
printf '%s\n' "$scratch/source"
