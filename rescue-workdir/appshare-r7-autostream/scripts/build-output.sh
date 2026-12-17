#!/bin/bash
# One invocation owns one scratch directory. Verified products leave it by
# atomic directory publication, so cleanup never touches a last-good bundle.
build_output_begin() {
    local kind="$1" temporary base
    build_kind="$kind"
    umask 077
    base="${APPSHARE_ARTIFACTS_DIR:-$HOME/Library/Application Support/AppShare/artifacts}"
    [[ "$base" = /* && "$base" != / && ! -L "$base" ]] || return 1
    mkdir -p "$base" || return 1
    build_output_root="$(cd "$base" && pwd -P)" || return 1
    [[ ! "$build_output_root" = "$HOME/orca/tmp" && ! "$build_output_root" = "$HOME/orca/tmp/"* ]] || {
        printf 'AppShare artifacts must be outside Orca scratch.\n' >&2
        return 1
    }
    temporary="$(cd "${TMPDIR:-/tmp}" && pwd -P)" || return 1
    build_scratch="$(mktemp -d "$temporary/appshare-$kind.XXXXXXXX")" || return 1
    build_scratch_id="$(stat -f '%d:%i' "$build_scratch")" || return 1
    build_pending=""
}
build_output_cleanup() {
    if [[ -n "${build_pending:-}" && -d "$build_pending" && ! -L "$build_pending" &&
          "$(stat -f '%d:%i' "$build_pending")" == "$build_pending_id" ]]; then
        rm -rf "$build_pending"
    fi
    if [[ -n "${build_scratch:-}" && -d "$build_scratch" && ! -L "$build_scratch" &&
          "$(stat -f '%d:%i' "$build_scratch")" == "$build_scratch_id" ]]; then
        rm -rf "$build_scratch"
    fi
}
# Copy only named outputs and logs. A verifier runs against the actual published
# copy, before it becomes visible. Never copy a parental DerivedData or cache.
build_output_publish() {
    local original="$1" number="$2" verifier="$3" root="$4" path bundle item receipt
    shift 4
    [[ "$number" =~ ^[0-9]+$ && "$original" = "$build_scratch/"* &&
       -d "$original" && ! -L "$original" ]] || return 1
    build_pending="$(mktemp -d "$build_output_root/.pending-$build_kind-$number.XXXXXXXX")" || return 1
    build_pending_id="$(stat -f '%d:%i' "$build_pending")" || return 1
    path="$build_output_root/${build_pending##*/.pending-}"
    bundle="$build_pending/AppShare.app"
    /usr/bin/ditto "$original" "$bundle" || return 1
    "$verifier" "$bundle" "$number" || return 1
    for item in "$@"; do
        [[ "$item" = "$build_scratch/"* && ! -L "$item" ]] || return 1
        [[ ! -e "$item" ]] || /usr/bin/ditto "$item" "$build_pending/${item##*/}" || return 1
    done
    receipt="$build_pending/receipt.json"
    /usr/bin/python3 "$root/scripts/build-output-receipt.py" "$bundle" "$root" "$build_kind" "$number" >"$receipt" || return 1
    # Same-filesystem rename that can never replace a destination, even if
    # another publisher creates it between our checks (renamex_np RENAME_EXCL).
    /usr/bin/python3 "$root/scripts/rename-exclusive.py" "$build_pending" "$path" || return 1
    build_pending=""
    build_published="$path/AppShare.app"
}
