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
# replaced first and the stamp second, each by a rename, under a stable lock directory that is never
# renamed or removed; a failed build keeps the stored one.
#
#   scripts/stage-ipad-app.sh [--out DIR] [--force] [--take-lock]
#   scripts/stage-ipad-app.sh --print-inputs | --inputs-hash
#
# --take-lock is the explicit, conservative transition of a legacy (pre-v2) lock marker or of a
# stalled takeover claim: it acts only when the recorded owner is provably gone, and never by age.
#
# Test hooks (Tests/checks/ipad-stage): APPSHARE_STAGE_BUILD=<exe>, run as `<exe> <source> <products> <build>`,
# stands in for network/build.sh and xcodebuild and must leave <products>/AppShare.app;
# APPSHARE_STAGE_VERIFY=<exe>, run as `<exe> verify <ipa>`, stands in for the CLI built from the export;
# APPSHARE_STAGE_TOOLCHAIN replaces `xcodebuild -version` and APPSHARE_STAGE_GO the Go version in the stamp;
# APPSHARE_STAGE_PS=<exe>, run as `<exe> <pid>`, is the process observer instead of ps: it prints the
# pid's start token and exits 0 when it exists, exits 1 with nothing when it does not, and any other
# failure is unknown.
set -euo pipefail
printf 'error: the iPhone and iPad are the T3 app; build them from the T3 phone app (apps/mobile).\n' >&2
exit 2

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
out="$HOME/Library/Application Support/AppShare/ios-developer"
force=0
take_over=0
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
    echo "Usage: $0 [--out DIR] [--force] [--take-lock] | --print-inputs | --inputs-hash" >&2
    exit 2
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --out) [[ $# -ge 2 ]] || usage; out="$2"; shift 2 ;;
        --force) force=1; shift ;;
        --take-lock) take_over=1; shift ;;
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

# The lock: a stable directory, $out/.stage.lock, that is never renamed or removed, so every
# contender meets the same inode. A v2 owner is a complete record published at $lock/owner by a
# hard link (atomic, exclusive, never half written); it is unlinked only by its owner, last, after
# cleanup. $lock/format marks the directory as v2. A directory without it, or a legacy pid beside
# it, is an older or mixed stager's marker: it is never guessed dead; only --take-lock transitions
# it, and only when its owner is provably gone.
lock="$out/.stage.lock"
lock_format="appshare-stage-lock 2"
lock_tries=0
lock_held=0
owner_nonce=""
claim_identity=""
work=""
cleanup() {
    # The EXIT trap must never fail (set -e would cut it short and could change the run's status).
    if [[ -n "$work" ]]; then rm -rf "$work" || true; fi
    rm -f "$out/.$ipa_name.new.$$" "$out/.$stamp_name.new.$$" || true
    rm -f "$out"/.stage.tmp.$$.* || true
    if [[ -n "$claim_identity" ]]; then release_claim "$claim_identity" || true; fi
    if [[ "$lock_held" == 1 ]]; then
        # Last: unlink only our own record. The stable directory stays, so no contender ever meets
        # a half-removed lock, and nothing runs after this.
        if [[ -f "$lock/owner" && "$(record_field pid "$lock/owner")" == "$$" && "$(record_field nonce "$lock/owner")" == "$owner_nonce" ]]; then
            rm -f "$lock/owner" || true
        fi
        lock_held=0
    fi
    return 0
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP

temp_seq=0
temp_path() { temp_seq=$((temp_seq + 1)); printf '%s/.stage.tmp.%s.%s' "$out" "$$" "$temp_seq"; }

stat_inode() { /usr/bin/stat -f '%i' "$1" 2>/dev/null; }

# A file's identity: its inode and content. A replaced or rewritten file is a different identity.
file_identity() {
    local inode digest
    [[ -f "$1" ]] || return 1
    inode="$(stat_inode "$1")" || return 1
    digest="$(shasum -a 256 < "$1" 2>/dev/null | awk '{print $1}')" || return 1
    [[ -n "$digest" ]] || return 1
    printf '%s:%s\n' "$inode" "$digest"
}

record_field() { sed -n "s/^$1=//p" "$2" 2>/dev/null | head -n 1 || true; }

observe() {
    local pid="$1"
    if [[ -n "${APPSHARE_STAGE_PS:-}" ]]; then
        "$APPSHARE_STAGE_PS" "$pid" 2>/dev/null
    else
        /bin/ps -p "$pid" -o lstart= 2>/dev/null
    fi
}

# The owner is provably gone only when kill says exactly "no such process" (an EPERM owner of
# another user still exists) and the observer reports absence (exit 1, no token). Any other kill
# error, a token, or any other observer failure keeps the lock.
owner_gone() {
    local pid="$1" err seen rc
    [[ "$pid" =~ ^[1-9][0-9]*$ ]] || return 1
    [[ "$pid" == "$$" ]] && return 0   # pid reuse landed on us: the recorded process is gone
    err="$(LC_ALL=C /bin/kill -0 "$pid" 2>&1)" && return 1
    [[ "$err" == *"No such process"* ]] || return 1
    seen="$(observe "$pid")"; rc=$?
    [[ $rc -eq 1 && -z "$seen" ]]
}

record_nonce() { printf '%s.%s.%s' "$$" "$RANDOM" "$RANDOM"; }

# A complete owner record, written before it is published: pid, the process's start token (to tell
# a reused pid from the owner) and a nonce only this run knows.
write_record() {  # FILE NONCE
    local token
    token="$(observe "$$" 2>/dev/null | tr -s ' ' || true)"
    printf 'format=2\npid=%s\ntoken=%s\nnonce=%s\nhost=%s\nsince=%s\n' \
        "$$" "$token" "$2" "$(/bin/hostname)" "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" > "$1"
}

# The v2 marker, published like an owner (a complete file by hard link), so a reader never sees a
# half-written format.
publish_format() {
    local tmp
    if [[ -f "$lock/format" ]]; then
        [[ "$(cat "$lock/format")" == "$lock_format" ]] && return 0
        return 1
    fi
    tmp="$(temp_path)"
    printf '%s\n' "$lock_format" > "$tmp"
    ln "$tmp" "$lock/format" 2>/dev/null || true
    rm -f "$tmp"
    [[ -f "$lock/format" && "$(cat "$lock/format" 2>/dev/null)" == "$lock_format" ]]
}

init_lock() {
    [[ -L "$lock" ]] && return 1
    if [[ -e "$lock" && ! -d "$lock" ]]; then return 1; fi
    if [[ ! -d "$lock" ]]; then
        if mkdir -m 700 "$lock" 2>/dev/null; then publish_format || true; fi
    fi
    [[ -d "$lock" ]]
}

lock_wait() {  # WHY
    lock_tries=$((lock_tries + 1))
    [[ $lock_tries -le 600 ]] || die "another stage run ($1) holds $lock"
    [[ $lock_tries -eq 1 ]] && say "waiting for another stage run ($1)"
    sleep 1
}

# Remove the takeover claim only when it is still the one we made.
release_claim() {  # IDENTITY
    if [[ -n "$1" && "$(file_identity "$lock/takeover" 2>/dev/null)" == "$1" ]]; then
        rm -f "$lock/takeover"
    fi
    [[ "$claim_identity" == "$1" ]] && claim_identity=""
}

# Replace the owner only after winning the takeover claim and re-reading the same dead owner. No
# lock is renamed or moved: the claim is a complete record published by a hard link, and the owner
# is replaced by unlink plus the same exclusive link, never by mv over a possibly canonical path.
reclaim() {  # OWNER-IDENTITY NONCE
    local identity="$1" nonce="$2" claim_tmp pid token owner_tmp
    claim_tmp="$(temp_path)"
    write_record "$claim_tmp" "$(record_nonce)"
    if ! ln "$claim_tmp" "$lock/takeover" 2>/dev/null; then rm -f "$claim_tmp"; return 1; fi
    rm -f "$claim_tmp"
    claim_identity="$(file_identity "$lock/takeover")" || return 1
    if [[ "$(file_identity "$lock/owner" 2>/dev/null)" != "$identity" ]]; then
        release_claim "$claim_identity"; return 1
    fi
    pid="$(record_field pid "$lock/owner")"
    token="$(record_field token "$lock/owner")"
    if ! owner_gone "$pid" "$token"; then
        release_claim "$claim_identity"; return 1
    fi
    [[ "$(file_identity "$lock/takeover" 2>/dev/null)" == "$claim_identity" ]] || return 1
    rm -f "$lock/owner"   # the judged owner, unchanged since the identity re-read
    owner_tmp="$(temp_path)"
    write_record "$owner_tmp" "$nonce"
    if ln "$owner_tmp" "$lock/owner" 2>/dev/null; then
        rm -f "$owner_tmp"
        release_claim "$claim_identity"
        say "taking over the lock of exited process $pid"
        owner_nonce="$nonce"
        lock_held=1
        return 0
    fi
    rm -f "$owner_tmp"
    release_claim "$claim_identity"
    return 1
}

# --take-lock: the only way out of a legacy or mixed marker, and only when nothing in it can be
# alive: exactly a pid file (plus the v2 format), no owner or claim, a numeric pid that kill
# reports gone and the observer does not find. Never by age: a paused initializer looks the same.
transition_legacy() {
    local entries pid
    [[ -d "$lock" && ! -L "$lock" ]] || return 1
    entries="$(/bin/ls -A "$lock" 2>/dev/null)" || return 1
    case "$entries" in
        pid) ;;
        $'format\npid') [[ -f "$lock/format" && "$(cat "$lock/format" 2>/dev/null)" == "$lock_format" ]] || return 1 ;;
        *) return 1 ;;
    esac
    [[ -e "$lock/owner" || -e "$lock/takeover" ]] && return 1
    [[ -f "$lock/pid" ]] || return 1
    pid="$(cat "$lock/pid" 2>/dev/null)" || return 1
    owner_gone "$pid" "" || return 1
    say "taking over the legacy stage lock of exited process $pid"
    rm -f "$lock/pid" || return 1
    publish_format || return 1
}

# --take-lock: remove a takeover claim only when its owner is provably gone too.
transition_claim() {
    local identity pid token
    identity="$(file_identity "$lock/takeover")" || return 1
    pid="$(record_field pid "$lock/takeover")"
    token="$(record_field token "$lock/takeover")"
    owner_gone "$pid" "$token" || return 1
    say "removing the takeover claim of exited process $pid"
    [[ "$(file_identity "$lock/takeover" 2>/dev/null)" == "$identity" ]] || return 1
    rm -f "$lock/takeover"
}

take_lock() {
    local pid token identity owner_tmp nonce
    while :; do
        if ! init_lock; then lock_wait "the lock path $lock is not a directory"; continue; fi
        if [[ -e "$lock/pid" || -L "$lock/pid" ]]; then
            if [[ ! -f "$lock/pid" ]]; then lock_wait "legacy marker is not a readable file"; continue; fi
            pid="$(cat "$lock/pid" 2>/dev/null || true)"
            if [[ "$take_over" == 1 ]] && transition_legacy; then continue; fi
            lock_wait "legacy lock, pid ${pid:-?}; --take-lock transitions it only when that process is gone"
            continue
        fi
        if [[ -e "$lock/takeover" ]]; then
            if [[ "$take_over" == 1 ]] && transition_claim; then continue; fi
            lock_wait "a lock takeover is in progress"
            continue
        fi
        if [[ ! -f "$lock/format" || "$(cat "$lock/format" 2>/dev/null)" != "$lock_format" ]]; then
            lock_wait "the lock directory is not initialized"
            continue
        fi
        nonce="$(record_nonce)"
        owner_tmp="$(temp_path)"
        write_record "$owner_tmp" "$nonce"
        if ln "$owner_tmp" "$lock/owner" 2>/dev/null; then
            rm -f "$owner_tmp"
            owner_nonce="$nonce"
            lock_held=1
            return 0
        fi
        rm -f "$owner_tmp"
        identity="$(file_identity "$lock/owner")" || { lock_wait "the lock owner is unreadable"; continue; }
        pid="$(record_field pid "$lock/owner")"
        token="$(record_field token "$lock/owner")"
        if owner_gone "$pid" "$token" && reclaim "$identity" "$nonce"; then return 0; fi
        lock_wait "pid ${pid:-?}"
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
