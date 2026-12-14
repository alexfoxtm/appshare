#!/bin/bash
# EmbeddedStatusProof: the iOS embedded-network status decoding of the AppShare
# upstream (Sill), verified from a read-only upstream checkout.
#
# EmbeddedStatus.swift (Foundation only) is compiled for real with the probe;
# EmbeddedNetwork.swift (UIKit, AppShareNetwork, StreamProtocol) and
# TailscaleHost.swift (AppKit, Network, Observation, SillHostCore) cannot build
# on macOS with Foundation only, so the probe audits their identity merge and
# the dropBackend guard by exact source text.
#
#   EmbeddedStatusProof/run.sh --root <appshare-checkout>
#   APPSHARE_UPSTREAM_ROOT=<appshare-checkout> EmbeddedStatusProof/run.sh
#
# With no root it looks for a sibling `appshare-engine-status` checkout next to
# this fork's workspace and prints SKIP when that is missing, never a false PASS.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
root="${APPSHARE_UPSTREAM_ROOT:-}"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --root)
            if [[ $# -lt 2 ]]; then echo "embedded-status: --root needs a path" >&2; exit 2; fi
            root="$2"; shift 2 ;;
        --root=*) root="${1#--root=}"; shift ;;
        -h|--help)
            echo "Usage: run.sh [--root <appshare-checkout>]"
            exit 0 ;;
        *) echo "embedded-status: unknown argument: $1" >&2; exit 2 ;;
    esac
done

if [[ -z "$root" ]]; then
    workspaces="$(cd "$here/../../../../../../.." && pwd)"
    root="$workspaces/appshare-engine-status"
fi

required=(
    vendor/sill/Sources/SillMenuBar/EmbeddedStatus.swift
    vendor/sill/iOSClient/EmbeddedNetwork.swift
    vendor/sill/Sources/SillMenuBar/TailscaleHost.swift
)
for file in "${required[@]}"; do
    if [[ ! -f "$root/$file" ]]; then
        echo "SKIP embedded-status (missing $root/$file; pass --root or set APPSHARE_UPSTREAM_ROOT)"
        exit 0
    fi
done

swiftc_bin="$(command -v swiftc || true)"
if [[ -z "$swiftc_bin" ]] && command -v xcrun >/dev/null 2>&1; then
    swiftc_bin="$(xcrun --find swiftc 2>/dev/null || true)"
fi
if [[ -z "$swiftc_bin" ]]; then
    echo "embedded-status: no swiftc found (install the Xcode command line tools)" >&2
    exit 1
fi

tmp="$(mktemp -d "${TMPDIR:-/tmp}/embedded-status.XXXXXX")" || exit 1
trap 'rm -rf "$tmp"' EXIT

"$swiftc_bin" -o "$tmp/check" \
    "$root/vendor/sill/Sources/SillMenuBar/EmbeddedStatus.swift" \
    "$here/main.swift" || {
    echo "FAIL embedded-status (compile)" >&2
    exit 1
}

mkdir -p "$tmp/run"
TMPDIR="$tmp/run" "$tmp/check" "$root"
