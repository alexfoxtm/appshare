#!/usr/bin/env bash
# Reproducible offline proof runner for the AppShare Network iOS proof mains.
#
# Builds the shared macOS source closure (every top-level ios/*.swift except
# the four files with unguarded UIKit/Expo imports) together with one proof
# main at a time, in a disposable directory, and runs each proof with its own
# fresh TMPDIR. A proof passes only when it exits 0 with no FAIL lines; the
# check count is reported, never used as a gate.

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

PROOF_DIRS=(LANProof LANBrowseProof PresenterProof ScannerProof)

# Compiled into the app by the podspec's top-level `*.swift` glob, but each has
# an unguarded UIKit/Expo-family import, so they stay out of the macOS proof
# closure.
MACOS_EXCLUDED=(
  AppShareNetworkModule.swift
  AppSharePairingScanner.swift
  HomePairingPresentation.swift
  NetworkSignIn.swift
)

usage() {
  cat <<'EOF'
Usage: run-proofs.sh [options]

Compiles and runs the offline AppShare Network proof mains on macOS.

Options:
  --proof NAME   Run one proof. NAME is LAN, LANBrowse, Presenter or Scanner
                 (the full <NAME>Proof form also works). Repeatable.
  --list         List the available proofs and exit.
  --verbose, -v  Show the compile output and stream each proof's checks.
  --keep         Keep the disposable build directory (its path is printed).
  --sources      Print the resolved swiftc and the source closure, then exit.
  -h, --help     Show this help.

With no --proof, all four proofs run. Each proof gets a fresh TMPDIR, and the
runner requires exit status 0 with zero FAIL lines, printing:
  PASS <name> (<n> checks)
EOF
}

VERBOSE=0
KEEP=0
LIST_ONLY=0
SOURCES_ONLY=0
SELECTED=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    --proof)
      if [[ $# -lt 2 ]]; then
        echo "run-proofs: --proof needs a name (see --list)" >&2
        exit 2
      fi
      SELECTED+=("$2")
      shift 2
      ;;
    --proof=*)
      SELECTED+=("${1#--proof=}")
      shift
      ;;
    --list)
      LIST_ONLY=1
      shift
      ;;
    --verbose|-v)
      VERBOSE=1
      shift
      ;;
    --keep)
      KEEP=1
      shift
      ;;
    --sources)
      SOURCES_ONLY=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "run-proofs: unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

canonical_proof() {
  local wanted="$1" dir
  for dir in "${PROOF_DIRS[@]}"; do
    if [[ "$wanted" == "$dir" || "$wanted" == "${dir%Proof}" ]]; then
      printf '%s\n' "$dir"
      return 0
    fi
  done
  return 1
}

if [[ $LIST_ONLY -eq 1 ]]; then
  printf '%s\n' "${PROOF_DIRS[@]}"
  exit 0
fi

PROOFS=()
if [[ ${#SELECTED[@]} -eq 0 ]]; then
  PROOFS=("${PROOF_DIRS[@]}")
else
  for wanted in "${SELECTED[@]}"; do
    if ! dir="$(canonical_proof "$wanted")"; then
      echo "run-proofs: unknown proof '$wanted' (see --list)" >&2
      exit 2
    fi
    PROOFS+=("$dir")
  done
fi

SWIFTC="$(command -v swiftc || true)"
if [[ -z "$SWIFTC" ]] && command -v xcrun >/dev/null 2>&1; then
  SWIFTC="$(xcrun --find swiftc 2>/dev/null || true)"
fi
if [[ -z "$SWIFTC" ]]; then
  echo "run-proofs: no swiftc found (install the Xcode command line tools)" >&2
  exit 1
fi

SHARED_SOURCES=()
for file in "$SCRIPT_DIR"/*.swift; do
  [[ -e "$file" ]] || continue
  base="$(basename "$file")"
  skip=0
  for excluded in "${MACOS_EXCLUDED[@]}"; do
    if [[ "$base" == "$excluded" ]]; then
      skip=1
      break
    fi
  done
  if [[ $skip -eq 0 ]]; then
    SHARED_SOURCES+=("$file")
  fi
done

if [[ $SOURCES_ONLY -eq 1 ]]; then
  echo "swiftc: $SWIFTC"
  echo "shared sources (${#SHARED_SOURCES[@]}):"
  for file in "${SHARED_SOURCES[@]}"; do
    echo "  $file"
  done
  echo "proof mains:"
  for proof in "${PROOFS[@]}"; do
    echo "  $proof: $SCRIPT_DIR/$proof/main.swift"
  done
  exit 0
fi

TMP_ROOT="${TMPDIR:-/tmp}"
TMP_ROOT="${TMP_ROOT%/}"
BUILD_DIR="$(mktemp -d "$TMP_ROOT/appshare-network-proofs.XXXXXX")" || exit 1
cleanup() {
  if [[ $KEEP -eq 1 ]]; then
    printf 'Kept build directory: %s\n' "$BUILD_DIR" >&2
  else
    rm -rf "$BUILD_DIR"
  fi
}
trap cleanup EXIT

FAILED=0
for proof in "${PROOFS[@]}"; do
  main="$SCRIPT_DIR/$proof/main.swift"
  if [[ ! -f "$main" ]]; then
    echo "run-proofs: missing proof main: $main" >&2
    FAILED=$((FAILED + 1))
    continue
  fi

  binary="$BUILD_DIR/$proof"
  compile_log="$BUILD_DIR/$proof.compile.log"
  run_log="$BUILD_DIR/$proof.run.log"

  if [[ $VERBOSE -eq 1 ]]; then
    printf '+ %s -o %s <%d shared sources> %s\n' \
      "$SWIFTC" "$binary" "${#SHARED_SOURCES[@]}" "$main"
  fi

  if ! "$SWIFTC" -o "$binary" "${SHARED_SOURCES[@]}" "$main" >"$compile_log" 2>&1; then
    echo "FAIL $proof (compile)"
    sed 's/^/  /' "$compile_log" >&2
    FAILED=$((FAILED + 1))
    continue
  fi
  if [[ $VERBOSE -eq 1 ]]; then
    cat "$compile_log" >&2
  fi

  proof_tmp="$(mktemp -d "$BUILD_DIR/tmp-$proof.XXXXXX")"
  if [[ $VERBOSE -eq 1 ]]; then
    TMPDIR="$proof_tmp" "$binary" 2>&1 | tee "$run_log"
    status=${PIPESTATUS[0]}
  else
    TMPDIR="$proof_tmp" "$binary" >"$run_log" 2>&1
    status=$?
  fi

  passes="$(grep -c '^PASS ' "$run_log" || true)"
  fails="$(grep -c '^FAIL ' "$run_log" || true)"

  if [[ $status -ne 0 || $fails -ne 0 ]]; then
    echo "FAIL $proof ($passes passed, $fails failed, exit $status)"
    grep '^FAIL ' "$run_log" | sed 's/^/  /' || true
    if [[ $VERBOSE -eq 0 ]]; then
      tail -n 20 "$run_log" | sed 's/^/  /'
    fi
    FAILED=$((FAILED + 1))
  else
    echo "PASS $proof ($passes checks)"
  fi
done

if [[ $FAILED -ne 0 ]]; then
  exit 1
fi
