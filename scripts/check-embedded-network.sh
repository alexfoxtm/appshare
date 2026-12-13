#!/bin/bash
# The private coordinator and DERP run on loopback. The child-node sandbox
# rejects external network routes, the standalone daemon socket and other profiles.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
scratch_root="$HOME/orca/tmp"
mkdir -p "$scratch_root"
umask 077
scratch="$(mktemp -d "$scratch_root/appshare-network-test.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
cd "$root/network"
GOTOOLCHAIN=local GOPROXY=off GOTMPDIR="$scratch" APPSHARE_NETWORK_TEST_ROOT="$scratch" \
    go test -race -mod=readonly -tags ts_omit_logtail,ts_omit_portmapper -count=1 ./...
