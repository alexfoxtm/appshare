#!/bin/bash
# Signed Release build of the iPad app (dev.appshare.ipad).
# A free Personal Team profile lasts 7 days. --fresh-profile parks the cached
# profiles for this app so Xcode issues a new one. A successful build deletes
# those parked profiles. A failed build restores them. This script never installs.
set -euo pipefail
printf 'error: the iPhone and iPad are the T3 app; build them from the T3 phone app (apps/mobile).\n' >&2
exit 2

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/.." && pwd)"
# shellcheck source-path=SCRIPTDIR
# shellcheck source=mac-signing.sh
source "$here/mac-signing.sh"
# shellcheck source=scripts/build-output.sh
source "$here/build-output.sh"

bundle_id="dev.appshare.ipad"
team="${APPSHARE_IOS_TEAM:-$mac_team}"
udid="${APPSHARE_IPAD_UDID:-}"
expected_id="${team}.${bundle_id}"
build_root="${TMPDIR:-/tmp}"
profile_dirs=(
    "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
    "$HOME/Library/MobileDevice/Provisioning Profiles"
)

fresh=0
dry=0
backup=""
restore_needed=0
match_ids=()
match_paths=()
match_uuids=()
match_expires=()
# manifest.tsv lines are "<original path>\t<parked path>". A kill -9 skips the trap.
# shellcheck disable=SC2016 # copied later by a person; this shell must not expand it
restore_command='while IFS=$'"'"'\t'"'"' read -r src dest; do mkdir -p "$(dirname "$src")" && mv -f "$dest" "$src"; done < <backup>/manifest.tsv'

usage() {
    printf 'Usage: %s [--fresh-profile] [--dry-run]\n' "$0" >&2
    printf 'Build a signed Release iPad app for generic/platform=iOS.\n' >&2
    printf 'DEVELOPMENT_TEAM is pinned to %s.\n' "$mac_team" >&2
    printf 'APPSHARE_IPAD_UDID, when set, must be listed in ProvisionedDevices.\n' >&2
    printf -- '--fresh-profile parks profiles with exact identifiers %s and %s.share.\n' "$expected_id" "$expected_id" >&2
    printf 'A successful fresh-profile build deletes those parked profiles. On failure it restores them.\n' >&2
    printf 'If the process is killed, restore them with: %s\n' "$restore_command" >&2
    printf -- '--dry-run lists those profiles and the xcodebuild command, then exits.\n' >&2
}

# Printed once profiles are parked. stderr stays unbuffered if the process is killed.
announce_backup() {
    local manifest="$1" quoted
    printf -v quoted '%q' "$manifest"
    printf 'backup-directory: %s\n' "$(dirname "$manifest")" >&2
    # shellcheck disable=SC2016 # copied later by a person; this shell must not expand it
    printf 'restore-command: while IFS=$'"'"'\t'"'"' read -r src dest; do mkdir -p "$(dirname "$src")" && mv -f "$dest" "$src"; done < %s\n' "$quoted" >&2
}

die() {
    printf 'AppShare iPad signing: %s\n' "$*" >&2
    exit 1
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --fresh-profile) fresh=1 ;;
        --dry-run) dry=1 ;;
        -h|--help) usage; exit 0 ;;
        *) usage; exit 2 ;;
    esac
    shift
done

[[ "$team" == "$mac_team" ]] || die "APPSHARE_IOS_TEAM must match the pinned team $mac_team."
if [[ -n "$udid" && ! "$udid" =~ ^[0-9A-Fa-f-]+$ ]]; then
    die "APPSHARE_IPAD_UDID must contain only hexadecimal digits and dashes."
fi

version="$(tr -d '[:space:]' < "$root/VERSION")"
[[ -n "$version" && "$version" != *[!A-Za-z0-9._+-]* ]] || die "VERSION is empty or unsafe to pass to xcodebuild."

configure_xcode_command() {
    xcode_cmd=(
        /usr/bin/nice -n 10
        xcodebuild
        -project "$root/vendor/sill/iOSClient/Sill.xcodeproj"
        -scheme Sill
        -configuration Release
        -destination "generic/platform=iOS"
        -derivedDataPath "$derived"
        "DEVELOPMENT_TEAM=$team"
        CODE_SIGN_STYLE=Automatic
        -allowProvisioningUpdates
        "MARKETING_VERSION=$version"
        "CURRENT_PROJECT_VERSION=$build"
        build
    )
}

print_command() {
    local part
    printf 'xcodebuild-command:'
    for part in "$@"; do
        printf ' %q' "$part"
    done
    printf '\n'
}

decode_to_plist() {
    local file="$1" quiet="${2:-1}" plist err
    plist="$(mktemp)"
    err="$(mktemp)"
    if ! /usr/bin/security cms -D -i "$file" >"$plist" 2>"$err"; then
        if [[ "$quiet" == 0 ]]; then
            cat "$err" >&2
        fi
        rm -f "$plist" "$err"
        return 1
    fi
    rm -f "$err"
    if ! /usr/bin/plutil -lint "$plist" >/dev/null 2>&1; then
        rm -f "$plist"
        return 1
    fi
    printf '%s\n' "$plist"
}

field_raw() {
    local plist="$1" key="$2" value
    value="$(/usr/bin/plutil -extract "$key" raw -o - "$plist" 2>/dev/null)" || return 1
    printf '%s\n' "$value"
}

# Epoch seconds for a Zulu plist date. Fractional seconds are ignored.
zulu_epoch() {
    local raw="$1" trimmed
    trimmed="$raw"
    if [[ "$raw" == *.* ]]; then
        [[ "$raw" == *Z ]] || return 1
        trimmed="${raw%%.*}Z"
    fi
    [[ "$trimmed" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] || return 1
    date -j -u -f "%Y-%m-%dT%H:%M:%SZ" "$trimmed" "+%s"
}

format_zulu() {
    local raw="$1" epoch utc local_time
    epoch="$(zulu_epoch "$raw")" || return 1
    utc="$(TZ=UTC date -r "$epoch" "+%Y-%m-%d %H:%M:%S UTC")"
    local_time="$(TZ=America/New_York date -r "$epoch" "+%Y-%m-%d %H:%M:%S %Z")"
    printf '%s\n%s\n' "$utc" "$local_time"
}

profile_lists_udid() {
    local plist="$1" listing
    listing="$(/usr/libexec/PlistBuddy -c 'Print :ProvisionedDevices' "$plist" 2>/dev/null)" || return 1
    awk -v udid="$udid" '
        {
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", $0)
            if ($0 == udid) found = 1
        }
        END { exit !found }
    ' <<<"$listing"
}

collect_matches() {
    local dir file plist app_id uuid expires
    match_ids=()
    match_paths=()
    match_uuids=()
    match_expires=()
    for dir in "${profile_dirs[@]}"; do
        [[ -d "$dir" ]] || continue
        while IFS= read -r file; do
            [[ -n "$file" ]] || continue
            plist="$(decode_to_plist "$file" || true)"
            [[ -n "$plist" ]] || continue
            app_id="$(field_raw "$plist" "Entitlements.application-identifier" || true)"
            # Exact team-and-bundle id only. A wildcard or a name match stays put.
            if [[ "$app_id" != "$expected_id" && "$app_id" != "$expected_id.share" ]]; then
                rm -f "$plist"
                continue
            fi
            uuid="$(field_raw "$plist" UUID || true)"
            expires="$(field_raw "$plist" ExpirationDate || true)"
            rm -f "$plist"
            [[ -n "$uuid" && -n "$expires" ]] || die "matched profile is missing UUID or ExpirationDate: $file"
            match_ids+=("$app_id")
            match_paths+=("$file")
            match_uuids+=("$uuid")
            match_expires+=("$expires")
        done < <(find "$dir" -maxdepth 1 \( -type f -o -type l \) | LC_ALL=C sort)
    done
}

restore_profiles() {
    local line src dest failed i n
    local lines=()
    failed=0
    [[ -n "$backup" && -f "$backup/manifest.tsv" ]] || {
        printf 'AppShare iPad signing: backup manifest missing at %s\n' "${backup:-unknown}" >&2
        return 1
    }
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -n "$line" ]] || continue
        lines+=("$line")
    done < "$backup/manifest.tsv"
    n=${#lines[@]}
    if (( n > 0 )); then
        for ((i = n - 1; i >= 0; i--)); do
            src="${lines[$i]%%$'\t'*}"
            dest="${lines[$i]#*$'\t'}"
            if [[ -e "$dest" ]]; then
                mkdir -p "$(dirname "$src")"
                if ! mv -f "$dest" "$src"; then
                    printf 'AppShare iPad signing: could not restore %s. Backup remains at %s\n' "$src" "$backup" >&2
                    failed=1
                fi
            elif [[ ! -e "$src" ]]; then
                printf 'AppShare iPad signing: parked profile is missing for %s. Backup remains at %s\n' "$src" "$backup" >&2
                failed=1
            fi
        done
    fi
    if (( failed != 0 )); then
        return 1
    fi
    restore_needed=0
    rm -rf "$backup"
    backup=""
    printf 'AppShare iPad signing: restored the parked profiles.\n' >&2
}

on_exit() {
    local status=$?
    trap - EXIT
    if [[ "$restore_needed" == 1 ]]; then
        restore_profiles || status=1
    elif [[ -n "$backup" && ! -s "$backup/manifest.tsv" ]]; then
        rm -rf "$backup"
        backup=""
    fi
    build_output_cleanup || status=1
    exit "$status"
}
trap on_exit EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

if [[ "$fresh" == 1 ]]; then collect_matches; fi

if [[ "$dry" == 1 ]]; then
    build="$(python3 "$root/scripts/next-build-number.py" ipad --peek)"
    derived="$build_root/iphoneos-signed-$build.XXXXXX"
    configure_xcode_command
    printf 'profile-identifiers: %s %s\n' "$expected_id" "$expected_id.share"
    printf 'dry-run: changes nothing\n'
    if [[ "$fresh" == 1 ]]; then
        if ((${#match_paths[@]} == 0)); then
            printf 'would-move: none\n'
        else
            i=0
            for ((i = 0; i < ${#match_paths[@]}; i++)); do
                printf 'would-move: UUID=%s application-identifier=%s ExpirationDate=%s\n' \
                    "${match_uuids[$i]}" "${match_ids[$i]}" "${match_expires[$i]}"
            done
            printf 'backup: %s\n' "$restore_command"
        fi
    else
        printf 'would-move: none\n'
    fi
    print_command "${xcode_cmd[@]}"
    exit 0
fi

build="$(python3 "$root/scripts/next-build-number.py" ipad)"
build_output_begin iphoneos-signed
derived="$build_scratch/dd"
mkdir "$derived"
configure_xcode_command
net_log="$derived/network.log"
xcode_log="$derived/xcodebuild.log"
if ! /usr/bin/nice -n 10 "$root/network/build.sh" apple >"$net_log" 2>&1; then
    printf 'AppShare iPad signing: network/build.sh apple failed. Log: %s\n' "$net_log" >&2
    tail -n 80 "$net_log" >&2 || true
    exit 1
fi

if [[ "$fresh" == 1 && ${#match_paths[@]} -gt 0 ]]; then
    backup="$(mktemp -d "${TMPDIR:-/tmp}/appshare-ipad-profile-backup.XXXXXX")"
    : > "$backup/manifest.tsv"
    for ((i = 0; i < ${#match_paths[@]}; i++)); do
        src="${match_paths[$i]}"
        dest="$backup/$(printf '%03d' "$i")-$(basename "$src")"
        printf '%s\t%s\n' "$src" "$dest" >> "$backup/manifest.tsv"
        restore_needed=1
        mv "$src" "$dest"
    done
    announce_backup "$backup/manifest.tsv"
fi

if ! "${xcode_cmd[@]}" >"$xcode_log" 2>&1; then
    printf 'AppShare iPad signing: xcodebuild failed. Log: %s\n' "$xcode_log" >&2
    grep -E 'error:|BUILD FAILED' "$xcode_log" >&2 || tail -n 80 "$xcode_log" >&2 || true
    exit 1
fi

app="$derived/Build/Products/Release-iphoneos/AppShare.app"
[[ -d "$app" ]] || die "build did not produce $app"
python3 "$root/scripts/check-product-artifacts.py" --ipad "$app" --ipad-build "$build" >&2 ||
    die "the built app failed verification"

if ! /usr/bin/codesign --verify --deep --strict "$app" 2>"$derived/codesign.log"; then
    cat "$derived/codesign.log" >&2
    die "codesign --verify --deep --strict failed"
fi

info="$(/usr/bin/codesign --display --verbose=4 "$app" 2>&1)" || die "the built app has no readable signature."
if grep -Eq '^Signature=adhoc$|^CodeDirectory .*flags=0x[[:xdigit:]]+\([^)]*adhoc' <<<"$info"; then
    die "the built app is ad hoc signed."
fi
authority="$(awk '/^Authority=/ && !found++ { print substr($0, 11) }' <<<"$info")"
[[ "$authority" == "Apple Development: "?* ]] || die "Authority is not an Apple Development identity (${authority:-none})."
grep -Fxq "TeamIdentifier=$team" <<<"$info" || die "TeamIdentifier is not $team."
grep -Fxq "Identifier=$bundle_id" <<<"$info" || die "signing identifier is not $bundle_id."
team_found="$(awk -F= '/^TeamIdentifier=/ { print $2; exit }' <<<"$info")"

emb="$app/embedded.mobileprovision"
[[ -f "$emb" ]] || die "the built app has no embedded.mobileprovision."
emb_plist="$(decode_to_plist "$emb" 0)" || die "could not decode embedded.mobileprovision."
emb_id="$(field_raw "$emb_plist" "Entitlements.application-identifier" || true)"
emb_uuid="$(field_raw "$emb_plist" UUID || true)"
emb_name="$(field_raw "$emb_plist" Name || true)"
emb_created="$(field_raw "$emb_plist" CreationDate || true)"
emb_expires="$(field_raw "$emb_plist" ExpirationDate || true)"
if [[ -n "$udid" ]]; then
    profile_lists_udid "$emb_plist" || {
        rm -f "$emb_plist"
        die "ProvisionedDevices does not contain APPSHARE_IPAD_UDID."
    }
fi
rm -f "$emb_plist"

[[ "$emb_id" == "$expected_id" ]] || die "embedded application-identifier is ${emb_id:-missing}."
[[ -n "$emb_uuid" && -n "$emb_name" && -n "$emb_created" && -n "$emb_expires" ]] ||
    die "embedded profile is missing UUID, Name, CreationDate, or ExpirationDate."

ext_profile="$app/PlugIns/AppShareShareExtension.appex/embedded.mobileprovision"
ext_plist="$(decode_to_plist "$ext_profile" 0)" || die "could not decode Share extension profile."
ext_uuid="$(field_raw "$ext_plist" UUID || true)"
rm -f "$ext_plist"
[[ -n "$ext_uuid" ]] || die "Share extension profile UUID is missing."
if [[ "$fresh" == 1 && ${#match_uuids[@]} -gt 0 ]]; then
    for old in "${match_uuids[@]}"; do
        if [[ "$old" == "$emb_uuid" || "$old" == "$ext_uuid" ]]; then
            die "Xcode reused profile $emb_uuid instead of issuing a new one."
        fi
    done
fi

created_lines="$(format_zulu "$emb_created")" || die "unexpected CreationDate: $emb_created"
expires_lines="$(format_zulu "$emb_expires")" || die "unexpected ExpirationDate: $emb_expires"
created_utc="${created_lines%%$'\n'*}"
created_ny="${created_lines#*$'\n'}"
expires_utc="${expires_lines%%$'\n'*}"
expires_ny="${expires_lines#*$'\n'}"
expires_epoch="$(zulu_epoch "$emb_expires")" || die "unexpected ExpirationDate: $emb_expires"
now_epoch="$(date "+%s")"
remain=$((expires_epoch - now_epoch))
days_left="$(awk -v r="$remain" 'BEGIN { printf "%.1f", r / 86400 }')"

verify_published_ipad() {
    /usr/bin/codesign --verify --deep --strict "$1" &&
        python3 "$root/scripts/check-product-artifacts.py" --ipad "$1" --ipad-build "$2" >&2
}
build_output_publish "$app" "$build" verify_published_ipad "$root" "$net_log" "$xcode_log" "$app.dSYM" ||
    die "verified package could not be published; previous profile retained"
printf 'app: %s\n' "$build_published"
printf 'version: %s (%s)\n' "$version" "$build"
printf 'profile-uuid: %s\n' "$emb_uuid"
printf 'profile-name: %s\n' "$emb_name"
printf 'creation-date-utc: %s\n' "$created_utc"
printf 'creation-date-new-york: %s\n' "$created_ny"
printf 'expiration-raw: %s\n' "$emb_expires"
printf 'expiration-date-utc: %s\n' "$expires_utc"
printf 'expiration-date-new-york: %s\n' "$expires_ny"
printf 'days-left: %s\n' "$days_left"
if (( remain <= 2 * 86400 )); then
    printf 'warning: profile expires in %s days\n' "$days_left"
fi
printf 'authority: %s\n' "$authority"
printf 'team-identifier: %s\n' "$team_found"
printf 'codesign-verify: pass\n'
if [[ "$fresh" == 1 ]]; then
    if ((${#match_uuids[@]} == 0)); then
        printf 'profile-refresh: none -> %s\n' "$emb_uuid"
    else
        for old in "${match_uuids[@]}"; do
            printf 'profile-refresh: %s -> %s\n' "$old" "$emb_uuid"
        done
    fi
    if [[ "$restore_needed" == 1 ]]; then
        # Both fresh profiles may cover a subset of the previously provisioned devices. Keep
        # their older exact profiles available to other devices if either profile lost coverage.
        if ! python3 - "$app" "$backup/manifest.tsv" <<'PY_COVERAGE'
import pathlib, plistlib, subprocess, sys
def profile(path):
    return plistlib.loads(subprocess.check_output(["security", "cms", "-D", "-i", str(path)]))
app = pathlib.Path(sys.argv[1])
new = [profile(b / "embedded.mobileprovision") for b in (app, app / "PlugIns/AppShareShareExtension.appex")]
covered = {p["Entitlements"]["application-identifier"]: set(p["ProvisionedDevices"]) for p in new}
for line in pathlib.Path(sys.argv[2]).read_text().splitlines():
    p = profile(line.split("\t")[1])
    if set(p.get("ProvisionedDevices", [])) - covered[p["Entitlements"]["application-identifier"]]:
        sys.exit(1)
PY_COVERAGE
        then
            restore_profiles || die "could not restore profiles covering other devices"
            printf 'retained profiles covering other devices\n'
            exit 0
        fi
        restore_needed=0
        if ! rm -rf "$backup"; then
            printf 'backup-deleted: no\n'
            die "checks passed; remove the parked profiles manually: $backup"
        fi
        backup=""
        printf 'backup-deleted: yes\n'
    else
        printf 'backup-deleted: none\n'
    fi
fi
