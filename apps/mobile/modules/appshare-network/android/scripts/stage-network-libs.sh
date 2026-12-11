#!/usr/bin/env bash
# Stages the P0-built AppShare engine slices into this module, hash verified.
#
#   APPSHARE_NETWORK_LIBS=/path/to/network-libs/android \
#     scripts/stage-network-libs.sh [--check] [--require]
#
# The source layout is the P0 receipt's: jniLibs/<abi>/libappshare_net.so and
# assets/NetworkNotices.txt. Nothing staged here is committed (see .gitignore):
# every copy is checked against network-libs.sha256 before and after.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source_dir="${APPSHARE_NETWORK_LIBS:-$HOME/orca/tmp/appshare-mobile-070/network-libs/android}"
manifest="$here/network-libs.sha256"
dest="$here/src/main"

check=false
require=false
for arg in "$@"; do
  case "$arg" in
    --check) check=true ;;
    --require) require=true ;;
    *) echo "usage: $0 [--check] [--require]" >&2; exit 2 ;;
  esac
done

verify() {
  local dir="$1"
  ( cd "$dir" && shasum -a 256 -c "$manifest" )
}

if $check; then
  verify "$dest"
  exit 0
fi

if [[ ! -d "$source_dir" ]]; then
  if $require; then
    echo "No P0 output at $source_dir" >&2
    exit 1
  fi
  echo "No P0 output at $source_dir; nothing staged."
  exit 0
fi

# The source must match the receipt's hashes exactly before anything is copied.
verify "$source_dir"

while read -r _hash path; do
  mkdir -p "$dest/$(dirname "$path")"
  cp "$source_dir/$path" "$dest/$path"
done < "$manifest"

# And the copy must match too: a short write is a failed stage, not a warning.
verify "$dest"
echo "Staged and verified $(wc -l < "$manifest" | tr -d ' ') files from $source_dir"
