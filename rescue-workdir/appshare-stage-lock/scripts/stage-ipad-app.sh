#!/bin/bash
# Store the unsigned iPad app (dev.appshare.ipad) outside AppShare.app, for Settings › iPhone & iPad
# to sign with the developer certificate and install: <out>/AppShare.ipa and AppShare.ipa.stamp, by
# default in ~/Library/Application Support/AppShare/ios-developer. scripts/deploy-mac-app.sh runs it
# before it replaces the installed app. AppShare.app never carries the iPad app.
#
# It rebuilds only when the iOS inputs change: the stamp holds a hash over the input trees at HEAD
# (the `inputs` list below: everything Sill.xcodeproj builds from, and this script), the IPA's sha256,
# its version and build, and the Xcode and Go that built it. The build is made from `git archive HEAD`, so the
# stamp describes exactly the bytes built; uncommitted changes are left out, and said so. The IPA is
# replaced first and the stamp second, each by a rename, under a lock; a failed build keeps the stored
# one.
#
#   scripts/stage-ipad-app.sh [--out DIR] [--force]
#   scripts/stage-ipad-app.sh --print-inputs | --inputs-hash
#
# Test hooks (Tests/checks/ipad-stage): APPSHARE_STAGE_BUILD=<exe>, run as `<exe> <source> <products> <build>`,
# stands in for network/build.sh and xcodebuild and must leave <products>/AppShare.app;
# APPSHARE_STAGE_VERIFY=<exe>, run as `<exe> verify <ipa>`, stands in for the CLI built from the export;
# APPSHARE_STAGE_TOOLCHAIN replaces `xcodebuild -version` and APPSHARE_STAGE_GO the Go version in the stamp;
# APPSHARE_STAGE_PS=<exe>, run as `<exe> <pid>`, observes processes instead of ps, printing the pid's
# start token (nothing when it is gone).
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
out="$HOME/Library/Application Support/AppShare/ios-developer"
force=0
mode=stage

# Everything the iPad app is built from, relative to the repository root. Tests/checks/ipad-stage
# fails when Sill.xcodeproj or the package gains an input this list does not cover.
inputs=(
    VERSION
    network
    scripts/stage-ipad-app.sh
    scripts/next-build-number.py
    scripts/check-product-artifacts.py
    vendor/sill/LICENSE
    vendor/sill/Package.swift
    vendor/sill/Sources/AppShareNetwork
    vendor/sill/Sources/ApprovalCore
    vendor/sill/Sources/SillAudio
    vendor/sill/Sources/StreamProtocol
    vendor/sill/iOSClient
)
ipa_name=AppShare.ipa
stamp_name=AppShare.ipa.stamp
bundle_id=dev.appshare.ipad

usage() {
    echo "Usage: $0 [--out DIR] [--force] | --print-inputs | --inputs-hash" >&2
    exit 2
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --out) [[ $# -ge 2 ]] || usage; out="$2"; shift 2 ;;
        --force) force=1; shift ;;
        --print-inputs) mode=print; shift ;;
        --inputs-hash) mode="hash"; shift ;;
        *) usage ;;
    esac
done

say() { printf '[stage-ipad-app] %s\n' "$*" >&2; }
die() { say "FAILED: $*"; exit 1; }

if [[ "$mode" == print ]]; then
    printf '%s\n' "${inputs[@]}"
    exit 0
fi

git -C "$root" rev-parse --verify -q HEAD >/dev/null || die "no commit at HEAD in $root"
head_sha="$(git -C "$root" rev-parse HEAD)"

# The input trees at HEAD: every blob's mode, id and path, hashed. A missing input fails, so a renamed
# folder cannot drop out of the stamp unnoticed.
inputs_hash() {
    local path listing
    for path in "${inputs[@]}"; do
        listing="$(git -C "$root" ls-tree -r --full-tree HEAD -- "$path")"
        [[ -n "$listing" ]] || die "input $path is not in HEAD"
        printf '%s\n' "$listing"
    done | shasum -a 256 | awk '{print $1}'
}
input_hash="$(inputs_hash)"
if [[ "$mode" == hash ]]; then
    printf '%s\n' "$input_hash"
    exit 0
fi

toolchain="${APPSHARE_STAGE_TOOLCHAIN:-$(xcodebuild -version 2>/dev/null | tr '\n' ' ' | sed 's/ *$//')}"
[[ -n "$toolchain" ]] || die "Xcode is not installed (xcodebuild -version failed)"

# network/build.sh takes the first runnable go on PATH; put a native arm64 one first, since an x86_64
# go (/usr/local/go/bin/go here) runs under Rosetta and builds the wrong host tools.
arm64_go() {
    local candidate
    while IFS= read -r candidate; do
        [[ -x "$candidate" ]] || continue
        if [[ "$("$candidate" env GOHOSTARCH 2>/dev/null)" == arm64 ]]; then
            dirname "$candidate"
            return 0
        fi
    done < <({ type -aP go || true; echo /opt/homebrew/bin/go; })
    return 1
}

# The Go that builds the network framework is in the stamp beside Xcode: another Go rebuilds.
if [[ -n "${APPSHARE_STAGE_GO:-}" ]]; then
    go_version="$APPSHARE_STAGE_GO"
else
    go_dir="$(arm64_go)" || die "no arm64 Go toolchain (brew install go)"
    go_version="$("$go_dir/go" env GOVERSION) $("$go_dir/go" env GOHOSTOS)/$("$go_dir/go" env GOHOSTARCH) ($go_dir/go)"
fi

stamp_value() { sed -n "s/^$1=//p" "$2" | head -n 1; }

mkdir -p "$out"
ipa="$out/$ipa_name"
stamp="$out/$stamp_name"

# The lock: a directory with the owner's pid. An owner that is provably gone is taken over; a lock
# whose owner cannot be read, or may still exist, is left alone.
lock="$out/.stage.lock"
lock_grace=30   # an ownerless lock this young may be an owner that has not written its pid yet
work=""
cleanup() {
    [[ -n "$work" ]] && rm -rf "$work"
    rm -f "$out/.$ipa_name.new.$$" "$out/.$stamp_name.new.$$"
    if [[ "$(cat "$lock/pid" 2>/dev/null)" == "$$" ]]; then
        rm -f "$lock/pid"
        rmdir "$lock" 2>/dev/null || true
    fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP

# The start token of a process: empty when it is gone, and unique to one process, so it tells the
# owner from a later process that reused its pid.
process_token() {
    local pid="$1"
    if [[ -n "${APPSHARE_STAGE_PS:-}" ]]; then
        "$APPSHARE_STAGE_PS" "$pid" 2>/dev/null || true
    else
        /bin/ps -p "$pid" -o lstart= 2>/dev/null | tr -s ' ' || true
    fi
}

# The owner's identity, re-read after taking the lock away: the pid file's inode, its content and
# the process token. Fails when the pid file cannot be read: then nothing is known about the owner.
owner_identity() {
    local dir="$1" inode pid
    if [[ ! -e "$dir/pid" ]]; then
        inode="$(/usr/bin/stat -f '%i' "$dir" 2>/dev/null)" || return 1
        printf 'ownerless:%s\n' "$inode"
        return 0
    fi
    inode="$(/usr/bin/stat -f '%i' "$dir/pid" 2>/dev/null)" || return 1
    pid="$(cat "$dir/pid" 2>/dev/null)" || return 1
    if [[ -z "$pid" ]]; then
        printf 'ownerless:%s\n' "$inode"
        return 0
    fi
    printf 'owner:%s|%s|%s\n' "$inode" "$pid" "$(process_token "$pid")"
}

# 0 only when the owner is provably gone: a numeric pid that kill cannot see and the observer does
# not find either. EPERM (a process of another user) or any doubt keeps the lock.
owner_gone() {
    local identity="$1" pid token
    [[ "$identity" == owner:* ]] || return 1
    pid="${identity#owner:*|}"; pid="${pid%%|*}"
    token="${identity##*|}"
    [[ "$pid" =~ ^[0-9]+$ ]] || return 1
    kill -0 "$pid" 2>/dev/null && return 1
    [[ -z "$token" ]]
}

# An ownerless lock is a crashed owner, or one between mkdir and its pid write: only an old one is
# taken over.
ownerless_old() {
    local dir="$1" mtime
    [[ -s "$dir/pid" ]] && return 1
    mtime="$(/usr/bin/stat -f '%m' "$dir" 2>/dev/null)" || return 1
    (( $(date +%s) - mtime >= lock_grace ))
}

# Take over only the lock judged stale: rename it away first (atomic, so one reclaimer wins the
# name), re-read the identity inside, and remove it only when unchanged. A changed owner - a reused
# pid or a newer lock - is put back, never removed.
reclaim() {
    local dir="$1" identity="$2" stale="$1.stale.$$" n=0
    while [[ -e "$stale" ]]; do n=$((n + 1)); stale="$dir.stale.$$.$n"; done
    mv "$dir" "$stale" 2>/dev/null || return 1
    if [[ "$(owner_identity "$stale")" == "$identity" ]]; then
        rm -rf "$stale"
        return 0
    fi
    mv "$stale" "$dir" 2>/dev/null || say "left $stale in place: its owner changed while it was taken over"
    return 1
}

take_lock() {
    local tries=0 identity owner
    while :; do
        if mkdir -m 700 "$lock" 2>/dev/null; then
            if printf '%s\n' "$$" > "$lock/pid" 2>/dev/null; then
                return 0
            fi
            rmdir "$lock" 2>/dev/null || true   # taken away before the pid landed: try again
            continue
        fi
        owner=""
        identity="$(owner_identity "$lock")" || identity=""
        if [[ -n "$identity" ]]; then
            if [[ "$identity" == ownerless:* ]]; then
                if ownerless_old "$lock" && reclaim "$lock" "$identity"; then
                    say "taking over a lock left without an owner"
                    continue
                fi
            else
                owner="${identity#owner:*|}"; owner="${owner%%|*}"
                if owner_gone "$identity" && reclaim "$lock" "$identity"; then
                    say "taking over the lock of exited process $owner"
                    continue
                fi
            fi
        fi
        tries=$((tries + 1))
        [[ $tries -le 600 ]] || die "another stage run (pid ${owner:-?}) holds $lock"
        [[ $tries -eq 1 ]] && say "waiting for another stage run (pid ${owner:-?})"
        sleep 1
    done
}
take_lock

# Up to date: the same inputs and Xcode, and the IPA's bytes still the stamp's. A shared build
# number must also be valid and match the stamp: an invalid one fails, a different one rebuilds.
# `+x` is presence: an empty APPSHARE_BUILD_NUMBER is set and must fail, same as the allocator.
if [[ "$force" == 0 && -f "$ipa" && -f "$stamp" ]]; then
    if [[ "$(stamp_value inputs "$stamp")" == "$input_hash" && "$(stamp_value toolchain "$stamp")" == "$toolchain" && "$(stamp_value go "$stamp")" == "$go_version" \
          && "$(shasum -a 256 "$ipa" | awk '{print $1}')" == "$(stamp_value sha256 "$stamp")" ]]; then
        shared_ok=1
        if [[ -n "${APPSHARE_BUILD_NUMBER+x}" ]]; then
            allocator="$(mktemp "${TMPDIR:-/tmp}/appshare-allocator.XXXXXX")"
            git -C "$root" show HEAD:scripts/next-build-number.py > "$allocator"
            shared="$(python3 "$allocator" ipad --peek)" || { rm -f "$allocator"; die "could not resolve APPSHARE_BUILD_NUMBER"; }
            rm -f "$allocator"
            if [[ "$shared" != "$(stamp_value build "$stamp")" ]]; then
                shared_ok=0
                say "shared build number $shared differs from the stamped build $(stamp_value build "$stamp"); rebuilding"
            fi
        fi
        if [[ "$shared_ok" == 1 ]]; then
            say "up to date: $(stamp_value version "$stamp") ($(stamp_value build "$stamp")) sha256 $(stamp_value sha256 "$stamp") inputs $input_hash"
            exit 0
        fi
    fi
fi

dirty="$(git -C "$root" status --porcelain -- "${inputs[@]}")"
if [[ -n "$dirty" ]]; then
    say "uncommitted changes in the iOS inputs are not built (the build is HEAD's):"
    printf '%s\n' "$dirty" >&2
fi

say "building $bundle_id from $head_sha (inputs $input_hash)"
work="$(mktemp -d "${TMPDIR:-/tmp}/appshare-ipad-stage.XXXXXX")"
src="$work/src"
products="$work/products"
mkdir -p "$src" "$products"
git -C "$root" archive --format=tar HEAD | tar -x -C "$src"
previous_build=0
if [[ -f "$stamp" ]]; then
    prior="$(stamp_value build "$stamp")"
    if [[ "$prior" =~ ^[0-9]{1,10}$ ]]; then previous_build="$prior"; fi
fi
reserved_build="$(python3 "$src/scripts/next-build-number.py" ipad --after "$previous_build")" ||
    die "could not reserve an iPad build number"

if [[ -n "${APPSHARE_STAGE_BUILD:-}" ]]; then
    "$APPSHARE_STAGE_BUILD" "$src" "$products" "$reserved_build" >&2 || die "the build failed; the stored iPad app is kept"
else
    [[ -n "${go_dir:-}" ]] || go_dir="$(arm64_go)" || die "no arm64 Go toolchain (brew install go)"
    version="$(cat "$src/VERSION")"
    (
        export PATH="$go_dir:$PATH"
        "$src/network/build.sh" apple >&2
        xcodebuild -project "$src/vendor/sill/iOSClient/Sill.xcodeproj" -scheme Sill -configuration Release \
            -destination generic/platform=iOS -derivedDataPath "$work/dd" \
            MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$reserved_build" CODE_SIGNING_ALLOWED=NO build >&2
    ) || die "the build failed; the stored iPad app is kept"
    ditto "$work/dd/Build/Products/Release-iphoneos/AppShare.app" "$products/AppShare.app"
    python3 "$src/scripts/check-product-artifacts.py" --ipad "$products/AppShare.app" --ipad-build "$reserved_build" >&2 ||
        die "the built app failed verification; the stored iPad app is kept"
fi
[[ -d "$products/AppShare.app" ]] || die "the build left no AppShare.app; the stored iPad app is kept"

mkdir -p "$work/ipa/Payload"
ditto "$products/AppShare.app" "$work/ipa/Payload/AppShare.app"
(cd "$work/ipa" && ditto -c -k --norsrc --keepParent Payload "$work/$ipa_name") || die "could not zip the IPA"

# The inventory (Payload/AppShare.app only, the bundle ID, a version, unsigned, no profile), by the
# engine's own check: the CLI built from the same export.
if [[ -n "${APPSHARE_STAGE_VERIFY:-}" ]]; then
    verifier="$APPSHARE_STAGE_VERIFY"
else
    swift build -c release --package-path "$src/vendor/sill" --scratch-path "$work/cli" \
        --product appshare-ipad-refresh >&2 || die "could not build the verifier"
    verifier="$work/cli/release/appshare-ipad-refresh"
fi
verified="$("$verifier" verify "$work/$ipa_name")" || die "the IPA failed its inventory check; the stored iPad app is kept"
json_value() { printf '%s' "$verified" | /usr/bin/plutil -extract "$1" raw -o - - 2>/dev/null; }
[[ "$(json_value bundleId)" == "$bundle_id" ]] || die "the IPA is not $bundle_id"
version="$(json_value version)"
build="$(json_value build)"
share="$(json_value shareExtension)"
[[ -n "$version" && -n "$build" ]] || die "the IPA has no version or build"
[[ "$build" == "$reserved_build" ]] || die "the IPA build is $build, expected $reserved_build; the stored iPad app is kept"
[[ "$share" == true || "$share" == false ]] || die "the IPA did not report its Share extension inventory"
if [[ "$share" == false && -f "$stamp" && "$(stamp_value shareExtension "$stamp")" == true ]]; then
    die "the staged iPad app would lose its Share extension; the stored iPad app is kept"
fi
sha="$(shasum -a 256 "$work/$ipa_name" | awk '{print $1}')"

# The IPA first, then its stamp, each by a rename on the same volume.
cp "$work/$ipa_name" "$out/.$ipa_name.new.$$"
mv -f "$out/.$ipa_name.new.$$" "$ipa"
{
    printf 'inputs=%s\n' "$input_hash"
    printf 'head=%s\n' "$head_sha"
    printf 'sha256=%s\n' "$sha"
    printf 'version=%s\n' "$version"
    printf 'build=%s\n' "$build"
    printf 'shareExtension=%s\n' "$share"
    printf 'toolchain=%s\n' "$toolchain"
    printf 'go=%s\n' "$go_version"
    printf 'stored=%s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
} > "$out/.$stamp_name.new.$$"
mv -f "$out/.$stamp_name.new.$$" "$stamp"
say "stored $version ($build) sha256 $sha inputs $input_hash in $out"
