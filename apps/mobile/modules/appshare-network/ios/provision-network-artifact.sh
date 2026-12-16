#!/bin/sh
# Provision the hash-verified Go engine framework for the Apple network bridge.
# The binary is never committed (see ios/.gitignore): this script copies the
# pinned framework from the pinned build output and checks every byte with shasum.
# Idempotent: a previous copy is removed first, so re-runs never nest.
#
# Usage: ./provision-network-artifact.sh [network-libs/apple-dir]
# Default source: ~/Library/Application Support/AppShare/artifacts/network-libs/apple
# Run from this ios/ directory. Exits non-zero unless every check passes.
set -eu
SRC="${1:-$HOME/Library/Application Support/AppShare/artifacts/network-libs/apple}"
DST_DIR="$(cd "$(dirname "$0")" && pwd)"
rm -rf "$DST_DIR/CAppShareNetwork.xcframework"
mkdir -p "$DST_DIR"
cp -R "$SRC/CAppShareNetwork.xcframework" "$DST_DIR/CAppShareNetwork.xcframework"
cp "$SRC/NetworkNotices.txt" "$DST_DIR/NetworkNotices.txt"
cd "$DST_DIR"
shasum -a 256 -c artifact-shasum-manifest.txt
echo "cedad0855c10781656ce5bc24ffb3487512da9aee429c5963a21dc18584a3642  NetworkNotices.txt" | shasum -a 256 -c -
echo "artifact provisioned and verified"
