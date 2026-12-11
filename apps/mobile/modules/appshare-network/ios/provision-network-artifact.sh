#!/bin/sh
# Provision the hash-verified Go engine framework for the Apple network bridge.
# The binary is never committed (see ios/.gitignore): this script copies the
# P0 slice from the pinned build output and checks every byte with shasum.
#
# Usage: ./provision-network-artifact.sh [network-libs/apple-dir]
# Default source: ~/orca/tmp/appshare-mobile-070/network-libs/apple
# Run from this ios/ directory. Exits non-zero unless `shasum -c` passes.
set -eu
SRC="${1:-$HOME/orca/tmp/appshare-mobile-070/network-libs/apple}"
DST_DIR="$(cd "$(dirname "$0")" && pwd)"
cp -R "$SRC/CAppShareNetwork.xcframework" "$DST_DIR/CAppShareNetwork.xcframework"
cd "$DST_DIR"
shasum -a 256 -c artifact-shasum-manifest.txt
echo "artifact provisioned and verified"
