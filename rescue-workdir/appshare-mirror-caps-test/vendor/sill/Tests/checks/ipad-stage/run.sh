#!/bin/bash
# scripts/stage-ipad-app.sh, run in a throwaway git repository with its test hooks (a fake build, a
# fake verifier and a fixed toolchain line), never xcodebuild or the real ios-developer folder: the
# first run builds; the next skips; an input commit, another Xcode or Go or a changed IPA rebuild, and a
# commit elsewhere does not; a failed build or verify keeps the stored IPA and stamp; the stamp's
# sha256 is the IPA's; no temporary file is left beside the stable lock directory, which stays released;
# a dead owner's lock is taken over; a missing input fails. Then lock.sh (the lock's own cases) and
# coverage.py: the real input list covers everything the iPad app is built from, and dropping any one
# input from it fails.
here="$(cd "$(dirname "$0")" && pwd)"
source "$here/../common.sh"
repo_root="$(cd "$root/../.." && pwd)"
failures=0 checks=0
check() {   # check DESCRIPTION COMMAND...
    local what="$1"; shift
    checks=$((checks + 1))
    if ! "$@"; then failures=$((failures + 1)); echo "FAIL: $what"; fi
}
fails() { ! "$@"; }

# Coverage: the real list covers the build, and each input it needs is needed.
inputs=(); while IFS= read -r i; do inputs+=("$i"); done < <("$repo_root/scripts/stage-ipad-app.sh" --print-inputs)
check "the input list covers everything the iPad app is built from" python3 "$here/coverage.py" "$repo_root" "${inputs[@]}"
for drop in "${inputs[@]}"; do
    [ "$drop" = scripts/stage-ipad-app.sh ] && continue   # the script itself: in the list so its own changes rebuild
    rest=(); for i in "${inputs[@]}"; do [ "$i" = "$drop" ] || rest+=("$i"); done
    check "dropping $drop from the inputs is noticed" fails python3 "$here/coverage.py" "$repo_root" "${rest[@]}" >/dev/null
done
check "the script is one of its own inputs" grep -qx '    scripts/stage-ipad-app.sh' "$repo_root/scripts/stage-ipad-app.sh"

t="$(mktemp -d "${TMPDIR:-/tmp}/ipad-stage-check.XXXXXX")"
trap 'rm -rf "$t"' EXIT
repo="$t/repo" store="$t/store" log="$t/log"
mkdir -p "$repo/scripts" "$repo/docs"
cp "$repo_root/scripts/stage-ipad-app.sh" "$repo/scripts/"
while IFS= read -r input; do
    case "$input" in
        scripts/stage-ipad-app.sh) ;;
        scripts/next-build-number.py|scripts/check-product-artifacts.py) cp "$repo_root/$input" "$repo/$input" ;;
        VERSION) echo 0.6.2 > "$repo/VERSION" ;;
        *.swift|*/LICENSE) mkdir -p "$repo/$(dirname "$input")"; echo "$input" > "$repo/$input" ;;
        *) mkdir -p "$repo/$input"; echo "$input" > "$repo/$input/file" ;;
    esac
done < <("$repo_root/scripts/stage-ipad-app.sh" --print-inputs)
echo docs > "$repo/docs/README"
git -C "$repo" init -q
commit() { git -C "$repo" add -A && git -C "$repo" -c user.name=check -c user.email=check@invalid commit -q -m "$1"; }
commit first

# The fake build counts its runs; FAKE_FAIL=build or verify fails that step.
cat > "$t/build" <<'B'
#!/bin/bash
n=$(( $(cat "$COUNT" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$COUNT"
[ "${FAKE_FAIL:-}" = build ] && exit 1
mkdir -p "$2/AppShare.app"; echo "build $n $(cat "$1/VERSION")" > "$2/AppShare.app/AppShare"
printf '%s\n' "$3" > "$2/AppShare.app/build"
cat "$1/VERSION" > "$2/AppShare.app/version"
if [ "${FAKE_SHARE:-}" = complete ]; then
    ext="$2/AppShare.app/PlugIns/AppShareShareExtension.appex"
    mkdir -p "$ext"
    printf 'share extension\n' > "$ext/AppShareShareExtension"
fi
B
cat > "$t/verify" <<'V'
#!/bin/bash
[ "${FAKE_FAIL:-}" = verify ] && exit 1
[ "$1" = verify ] && [ -f "$2" ] || exit 1
build="$(/usr/bin/unzip -p "$2" Payload/AppShare.app/build)"
version="$(/usr/bin/unzip -p "$2" Payload/AppShare.app/version)"
[ "${FAKE_FAIL:-}" = mismatch ] && build=$((build + 1))
share=false
if /usr/bin/unzip -p "$2" Payload/AppShare.app/PlugIns/AppShareShareExtension.appex/AppShareShareExtension >/dev/null 2>&1; then share=true; fi
printf '{"bundleId":"dev.appshare.ipad","version":"%s","build":"%s","sha256":"x","shareExtension":%s}\n' "$version" "$build" "$share"
V
chmod +x "$t/build" "$t/verify"
export COUNT="$t/count" APPSHARE_STAGE_BUILD="$t/build" APPSHARE_STAGE_VERIFY="$t/verify" APPSHARE_STAGE_TOOLCHAIN="Xcode check" APPSHARE_STAGE_GO="go check"
export APPSHARE_BUILD_STATE_DIR="$t/build-state"
unset APPSHARE_BUILD_NUMBER
stage() { "$repo/scripts/stage-ipad-app.sh" --out "$store" 2>"$log"; }
runs() { [ "$(cat "$COUNT" 2>/dev/null || echo 0)" = "$1" ]; }
value() { sed -n "s/^$1=//p" "$store/AppShare.ipa.stamp"; }
sha_ok() { [ "$(shasum -a 256 "$store/AppShare.ipa" | awk '{print $1}')" = "$(value sha256)" ]; }
clean() {
    # The stable lock directory stays; nothing may be held in it or left beside it.
    [ -z "$(find "$store" -mindepth 1 -name '.*' -not -path "$store/.stage.lock" -not -path "$store/.stage.lock/format" | head -n 1)" ]
}
logged() { grep -q "$1" "$log"; }
ipa_unzips() { /usr/bin/unzip -p "$store/AppShare.ipa" Payload/AppShare.app/AppShare >/dev/null; }

check "the first run builds" stage
check "  once" runs 1
check "  the IPA holds Payload/AppShare.app" ipa_unzips
check "  the stamp's sha256 is the IPA's" sha_ok
check "  the stamp's inputs are --inputs-hash" [ "$(value inputs)" = "$("$repo/scripts/stage-ipad-app.sh" --inputs-hash)" ]
first_build="$(value build)"
check "  the stamp's head, version, reserved build, toolchain, go" [ "$(value head)" = "$(git -C "$repo" rev-parse HEAD)" -a "$(value version)" = 0.6.2 -a "$first_build" -gt 18 -a "$(value toolchain)" = "Xcode check" -a "$(value go)" = "go check" ]
check "  no temporary file or lock left" clean
first_ipa="$(shasum -a 256 < "$store/AppShare.ipa")"

check "the second run skips" stage
check "  without building" runs 1
check "  and says up to date" logged "up to date: 0.6.2 ($first_build)"
check "  retaining its reserved build" [ "$(value build)" = "$first_build" ]

echo more >> "$repo/docs/README"; commit "not an input"
check "a commit outside the inputs skips" stage
check "  without building" runs 1

echo dirty >> "$repo/vendor/sill/iOSClient/file"
check "uncommitted input changes skip, and are named" stage
check "  without building" runs 1
git -C "$repo" checkout -q -- vendor/sill/iOSClient/file

echo change >> "$repo/vendor/sill/iOSClient/file"; commit "an input"
check "an input commit rebuilds" stage
check "  once more" runs 2
check "  with the new inputs hash" [ "$(value inputs)" = "$("$repo/scripts/stage-ipad-app.sh" --inputs-hash)" ]
check "  and the new IPA" sha_ok

check "another Xcode rebuilds" env APPSHARE_STAGE_TOOLCHAIN="Xcode other" "$repo/scripts/stage-ipad-app.sh" --out "$store" 2>"$log"
check "  once more" runs 3
before_force="$(value build)"
check "--force rebuilds" env APPSHARE_STAGE_TOOLCHAIN="Xcode other" "$repo/scripts/stage-ipad-app.sh" --out "$store" --force 2>"$log"
check "  once more" runs 4
check "  with a higher build number" [ "$(value build)" -gt "$before_force" ]

echo tampered >> "$store/AppShare.ipa"
check "an IPA that is not the stamp's is rebuilt" env APPSHARE_STAGE_TOOLCHAIN="Xcode other" "$repo/scripts/stage-ipad-app.sh" --out "$store" 2>"$log"
check "  once more" runs 5
check "  and matches its stamp again" sha_ok

echo change >> "$repo/network/file"; commit "another input"
kept_ipa="$(shasum -a 256 < "$store/AppShare.ipa")" kept_stamp="$(shasum -a 256 < "$store/AppShare.ipa.stamp")"
kept() { [ "$(shasum -a 256 < "$store/AppShare.ipa")" = "$kept_ipa" ] && [ "$(shasum -a 256 < "$store/AppShare.ipa.stamp")" = "$kept_stamp" ]; }
check "a failed build fails the run" fails env FAKE_FAIL=build "$repo/scripts/stage-ipad-app.sh" --out "$store" 2>"$log"
check "  and says the stored app is kept" logged "the stored iPad app is kept"
check "  keeping the IPA and stamp" kept
check "  leaving nothing behind" clean
check "a failed inventory check fails the run" fails env FAKE_FAIL=verify "$repo/scripts/stage-ipad-app.sh" --out "$store" 2>"$log"
check "  keeping the IPA and stamp" kept
check "  leaving nothing behind" clean

check "a build that differs from its reservation is refused" fails env FAKE_FAIL=mismatch "$repo/scripts/stage-ipad-app.sh" --out "$store" 2>"$log"
check "  keeping the IPA and stamp" kept
check "  and identifies the build mismatch" logged "expected"

dead=999999; while kill -0 "$dead" 2>/dev/null; do dead=$((dead + 1)); done
printf 'format=2\npid=%s\ntoken=\nnonce=old\nhost=check\nsince=x\n' "$dead" > "$store/.stage.lock/owner"
check "a dead owner's lock is taken over" stage
check "  and said so" logged "taking over the lock of exited process $dead"
check "  and released" clean
check "  the build ran" [ "$first_ipa" != "$(shasum -a 256 < "$store/AppShare.ipa")" ]

built="$(cat "$COUNT")"
check "the same Xcode and Go skip" stage
check "  without building" runs "$built"
check "another Go rebuilds" env APPSHARE_STAGE_GO="go other" "$repo/scripts/stage-ipad-app.sh" --out "$store" 2>"$log"
check "  once more" runs $((built + 1))
check "  naming it in the stamp" [ "$(value go)" = "go other" ]

check "a complete package passes pre-promotion verification" env FAKE_SHARE=complete "$repo/scripts/stage-ipad-app.sh" --out "$store" --force 2>"$log"
check "  the staged extension is present" /usr/bin/unzip -p "$store/AppShare.ipa" Payload/AppShare.app/PlugIns/AppShareShareExtension.appex/AppShareShareExtension >/dev/null
check "  the stamp declares the extension" [ "$(value shareExtension)" = true ]
check "  the stamp binds the full IPA" sha_ok
kept_ipa="$(shasum -a 256 < "$store/AppShare.ipa")" kept_stamp="$(shasum -a 256 < "$store/AppShare.ipa.stamp")"
check "a later app-only build cannot displace the complete package" fails env FAKE_SHARE=absent "$repo/scripts/stage-ipad-app.sh" --out "$store" --force 2>"$log"
check "  the complete IPA and stamp are retained" kept

check "a shared build number is used instead of the counter" env APPSHARE_BUILD_NUMBER=250 APPSHARE_BUILD_STATE_DIR="$t/shared-state" "$repo/scripts/stage-ipad-app.sh" --out "$t/shared-store" --force 2>"$log"
check "  the stamp carries the shared build" [ "$(sed -n 's/^build=//p' "$t/shared-store/AppShare.ipa.stamp")" = "250" ]
check "  and no counter is consumed" [ ! -e "$t/shared-state/ipad.txt" ]

# The fast path must not skip a shared-number change: an existing store with a different shared
# number rebuilds, a matching one skips, and an invalid or empty one fails without --force.
before_shared="$(cat "$COUNT")"
check "a shared number different from the stamp rebuilds without --force" env APPSHARE_BUILD_NUMBER=251 APPSHARE_BUILD_STATE_DIR="$t/shared-state" "$repo/scripts/stage-ipad-app.sh" --out "$t/shared-store" 2>"$log"
check "  the stamp carries the new shared build" [ "$(sed -n 's/^build=//p' "$t/shared-store/AppShare.ipa.stamp")" = "251" ]
check "  once more" [ "$(cat "$COUNT")" = "$((before_shared + 1))" ]
check "a matching shared number skips without --force" env APPSHARE_BUILD_NUMBER=251 APPSHARE_BUILD_STATE_DIR="$t/shared-state" "$repo/scripts/stage-ipad-app.sh" --out "$t/shared-store" 2>"$log"
check "  without building" [ "$(cat "$COUNT")" = "$((before_shared + 1))" ]
check "an invalid shared number fails without --force" fails env APPSHARE_BUILD_NUMBER=0250 APPSHARE_BUILD_STATE_DIR="$t/shared-state" "$repo/scripts/stage-ipad-app.sh" --out "$t/shared-store" 2>"$log"
check "  and keeps the stored stamp" [ "$(sed -n 's/^build=//p' "$t/shared-store/AppShare.ipa.stamp")" = "251" ]
check "an empty shared number fails without --force" fails env APPSHARE_BUILD_NUMBER= APPSHARE_BUILD_STATE_DIR="$t/shared-state" "$repo/scripts/stage-ipad-app.sh" --out "$t/shared-store" 2>"$log"
check "  and keeps the stamp after the empty number" [ "$(sed -n 's/^build=//p' "$t/shared-store/AppShare.ipa.stamp")" = "251" ]

git -C "$repo" rm -rq vendor/sill/Sources/StreamProtocol; commit "an input gone"
check "a missing input fails" fails stage
check "  naming it" logged "input vendor/sill/Sources/StreamProtocol is not in HEAD"

check "the lock fixture passes" "$here/lock.sh"

echo "ipad-stage: $((checks - failures)) of $checks checks passed"
[ "$failures" = 0 ]
