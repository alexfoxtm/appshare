#!/usr/bin/env bash
# Preserve a discoverable entry point for callers of the old writer.
set -euo pipefail

usage() {
  cat <<'USAGE'
Gradle owns AppShare Network engine staging. From the Android Gradle root,
run :appshare-network:verifyAppShareNetworkLibsRelease with
-PappshareNetworkLibs=auto, required, or none. Packaging runs staging automatically.
Use APPSHARE_NETWORK_LIBS to select the read-only P0 source directory.
USAGE
}

if [[ "${1:-}" == --help && $# -eq 1 ]]; then
  usage
  exit 0
fi
usage >&2
exit 2
