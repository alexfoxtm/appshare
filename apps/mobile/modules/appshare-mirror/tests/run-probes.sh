#!/usr/bin/env bash
# Reproducible offline runner for the AppShare Mirror iOS Swift probes.
#
# Every *Probe.swift in this directory is a standalone @main compiled with the
# production sources it exercises, then run in a disposable directory with a
# fresh TMPDIR. A probe passes only when swiftc succeeds, the run exits 0, and
# the output carries a PASS line: a line starting "PASS " or a
# "... PROBE: ... passed" summary. No check counts are assumed or hardcoded.
#
# Source lists come from the probe header's swiftc comment when it has one,
# otherwise from the ios files whose types the probe references. A probe whose
# closure needs something this Mac cannot build offline (ExpoModulesCore/UIKit,
# AppShareNetwork) is reported SKIP with the exact missing dependency, and a
# probe with no recorded source list is SKIPped too, so a branch merge never
# silently disappears from the run.

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IOS_DIR="$(cd "$SCRIPT_DIR/../ios" && pwd)"

usage() {
  cat <<'EOF'
Usage: run-probes.sh [options]

Compiles and runs the offline AppShare Mirror Swift probes on macOS.

Options:
  --probe NAME   Run one probe. NAME is the file name without .swift, with or
                 without the Probe suffix (MirrorGeometry or
                 MirrorGeometryProbe). Repeatable.
  --list         List the available probes and exit.
  --verbose, -v  Show the compile command and stream each probe's output.
  --keep         Keep the disposable build directory (its path is printed).
  --sources      Print the resolved swiftc and each probe's source closure,
                 then exit.
  --self-check   Exercise the compile-log classifier against fixture logs:
                 the known offline-missing types must SKIP, the same log with
                 one unrelated error must FAIL.
  -h, --help     Show this help.

With no --probe, every probe runs. Each probe gets a fresh TMPDIR; a passing
probe prints:
  PASS <name>
Probes that need an unavailable dependency print:
  SKIP <name> (<reason>)
EOF
}

VERBOSE=0
KEEP=0
LIST_ONLY=0
SOURCES_ONLY=0
SELF_CHECK=0
SELECTED=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    --probe)
      if [[ $# -lt 2 ]]; then
        echo "run-probes: --probe needs a name (see --list)" >&2
        exit 2
      fi
      SELECTED+=("$2")
      shift 2
      ;;
    --probe=*)
      SELECTED+=("${1#--probe=}")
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
    --self-check)
      SELF_CHECK=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "run-probes: unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

PROBES=()
for file in "$SCRIPT_DIR"/*Probe.swift; do
  [[ -e "$file" ]] || continue
  PROBES+=("$(basename "$file" .swift)")
done

if [[ ${#PROBES[@]} -eq 0 ]]; then
  echo "run-probes: no *Probe.swift files in $SCRIPT_DIR" >&2
  exit 0
fi

canonical_probe() {
  local wanted="$1" probe
  for probe in "${PROBES[@]}"; do
    if [[ "$wanted" == "$probe" || "$wanted" == "${probe%Probe}" ]]; then
      printf '%s\n' "$probe"
      return 0
    fi
  done
  return 1
}

# The MirrorSession closure shared by the three probes that drive it. It is
# every macOS-buildable source the session needs; AppShareMirrorView.swift
# (ExpoModulesCore/UIKit) and HomeTerminalAdmission.swift (AppShareNetwork)
# are the two that cannot build offline, so the probes that reach them SKIP.
session_sources() {
  printf '%s\n' \
    MirrorTransport.swift \
    MirrorControlConsent.swift \
    MirrorPicturePolicy.swift \
    MirrorGeometry.swift \
    HomeTerminalWire.swift \
    MirrorRemoteLiveness.swift \
    MirrorLiveTransport.swift \
    MirrorAudio.swift \
    MirrorSession.swift \
    MirrorInputMode.swift \
    MirrorFocusPolicy.swift \
    MirrorFocusKeyboard.swift \
    MirrorReconnectPolicy.swift \
    MirrorModuleLifecycle.swift \
    MirrorLivePictureIngress.swift \
    MirrorIngressCore.swift \
    MirrorRenderDriver.swift
}

probe_sources() {
  case "$1" in
    HomeTerminalWireProbe)
      printf '%s\n' HomeTerminalWire.swift
      ;;
    HomeTerminalSuspensionProbe)
      printf '%s\n' HomeTerminalWire.swift HomeTerminalSuspension.swift
      ;;
    HomeTerminalViewerFocusProbe)
      printf '%s\n' HomeTerminalWire.swift
      ;;
    MirrorControlConsentProbe|MirrorPictureIdentityProbe)
      printf '%s\n' MirrorControlConsent.swift MirrorTransport.swift \
        MirrorPicturePolicy.swift MirrorGeometry.swift
      ;;
    MirrorFocusKeyboardProbe)
      printf '%s\n' MirrorFocusPolicy.swift MirrorFocusKeyboard.swift
      ;;
    MirrorKeyboardPressesProbe)
      printf '%s\n' MirrorControlConsent.swift MirrorTransport.swift \
        MirrorPicturePolicy.swift MirrorGeometry.swift MirrorKeyboardPresses.swift
      ;;
    MirrorGeometryProbe)
      printf '%s\n' MirrorGeometry.swift
      ;;
    MirrorAutoFPSProbe)
      printf '%s\n' MirrorTransport.swift MirrorControlConsent.swift \
        MirrorPicturePolicy.swift MirrorGeometry.swift
      ;;
    MirrorAudioCatalogProbe)
      printf '%s\n' MirrorAudio.swift MirrorTransport.swift MirrorPicturePolicy.swift \
        MirrorModuleLifecycle.swift MirrorControlConsent.swift MirrorGeometry.swift
      ;;
    MirrorPinchGestureProbe|MirrorPinchTransformProbe|MirrorBaseScaleProbe|MirrorFocalProbe|MirrorPinchTraceProbe)
      printf '%s\n' MirrorGeometry.swift MirrorPinch.swift
      ;;
    MirrorReconnectPolicyProbe)
      printf '%s\n' MirrorReconnectPolicy.swift MirrorRemoteLiveness.swift
      ;;
    MirrorPictureSuspensionProbe)
      printf '%s\n' MirrorPictureSuspension.swift
      ;;
    MirrorTrackpadProbe)
      printf '%s\n' MirrorGeometry.swift MirrorInputMode.swift
      ;;
    MirrorLiveTransportProbe|MirrorOwnedLinkProbe|MirrorRouteOwnerProbe)
      session_sources
      ;;
    *)
      return 1
      ;;
  esac
}

probe_skip_reason() {
  case "$1" in
    MirrorLiveTransportProbe|MirrorOwnedLinkProbe|MirrorRouteOwnerProbe)
      printf '%s\n' "MirrorSession.swift needs AppShareMirrorView (ExpoModulesCore/UIKit) and HomeRouteGate (AppShareNetwork), which do not build offline on macOS"
      ;;
  esac
}

# Succeeds only when every top-level `error:` line in a swiftc log is a
# consequence of the two types that cannot build offline. A log that merely
# contains those errors alongside anything else is a real failure, not a skip:
# an unrelated error must never hide behind the known ones.
#
# Known classes:
# - a reference to AppShareMirrorView or HomeRouteGate, the missing types;
# - the generic-argument complaint within two lines of a missing type in the
#   same file (the compiler type-checks bodies later, so it is not adjacent in
#   the log);
# - closure-parameter inference failures and the solver's "failed to produce
#   diagnostic" fallback, but only while AppShareMirrorView is missing: both
#   come from member lookups on its unresolved ShareTarget type.
compile_log_is_offline_skip() {
  local log="$1" line loc file rest lineno msg
  local missing_view=0 missing_gate=0 deferred=0
  local anchors=() cascades=()
  local anchor cascade a_file a_line c_file c_line anchored
  while IFS= read -r line; do
    case "$line" in
      " "*) continue ;; # diagnostic continuation, not a top-level error
    esac
    [[ "$line" == *": error: "* ]] || continue
    loc="${line%%: error: *}"
    msg="${line#*: error: }"
    file="${loc%%:*}"
    rest="${loc#*:}"
    lineno=0
    [[ "$rest" == [0-9]* ]] && lineno="${rest%%:*}"
    case "$msg" in
      "cannot find type 'AppShareMirrorView' in scope")
        missing_view=1
        anchors+=("$file:$lineno")
        ;;
      "cannot find type 'HomeRouteGate' in scope"|\
      "cannot find 'HomeRouteGate' in scope")
        missing_gate=1
        anchors+=("$file:$lineno")
        ;;
      "argument type '_' expected to be an instance of a class or class-constrained type")
        cascades+=("$file:$lineno")
        ;;
      "cannot infer type of closure parameter "*" without a type annotation"|\
      "failed to produce diagnostic for expression; please submit a bug report"*)
        deferred=$((deferred + 1))
        ;;
      *)
        return 1
        ;;
    esac
  done < "$log"
  [[ $missing_view -eq 1 || $missing_gate -eq 1 ]] || return 1
  # These only make sense while ShareTarget is unresolved.
  [[ $deferred -eq 0 || $missing_view -eq 1 ]] || return 1
  if [[ ${#cascades[@]} -gt 0 ]]; then
    for cascade in "${cascades[@]}"; do
      c_file="${cascade%:*}"
      c_line="${cascade##*:}"
      anchored=0
      for anchor in "${anchors[@]}"; do
        a_file="${anchor%:*}"
        a_line="${anchor##*:}"
        if [[ "$a_file" == "$c_file" ]] \
          && [[ $((c_line - a_line)) -le 2 && $((a_line - c_line)) -le 2 ]]; then
          anchored=1
          break
        fi
      done
      [[ $anchored -eq 1 ]] || return 1
    done
  fi
  return 0
}

# Fixture logs for --self-check: the classifier must accept the real skip
# shape and reject the same log once one unrelated error is added.
self_check() {
  local dir status=0
  dir="$(mktemp -d "${TMPDIR:-/tmp}/appshare-mirror-probes-check.XXXXXX")" || return 1
  cat >"$dir/skip.log" <<'EOF'
MirrorSession.swift:71:49: error: cannot find type 'AppShareMirrorView' in scope
MirrorSession.swift:146:51: error: cannot find type 'HomeRouteGate' in scope
MirrorSession.swift:262:5: error: cannot find 'HomeRouteGate' in scope
MirrorSession.swift:2284:38: error: cannot find type 'AppShareMirrorView' in scope
MirrorRouteOwnerProbe.swift:414:44: error: cannot infer type of closure parameter '_' without a type annotation
MirrorSession.swift:1547:17: error: cannot find type 'AppShareMirrorView' in scope
MirrorSession.swift:2285:20: error: argument type '_' expected to be an instance of a class or class-constrained type
MirrorOwnedLinkProbe.swift:503:41: error: failed to produce diagnostic for expression; please submit a bug report (https://swift.org/contributing/#reporting-bugs)
EOF
  cat >"$dir/extra.log" <<'EOF'
MirrorSession.swift:71:49: error: cannot find type 'AppShareMirrorView' in scope
MirrorSession.swift:146:51: error: cannot find type 'HomeRouteGate' in scope
MirrorSession.swift:777:7: error: cannot convert value of type 'Int' to expected argument type 'String'
EOF
  cat >"$dir/orphan.log" <<'EOF'
MirrorSession.swift:71:49: error: cannot find type 'AppShareMirrorView' in scope
MirrorSession.swift:999:20: error: argument type '_' expected to be an instance of a class or class-constrained type
EOF
  cat >"$dir/inference-orphan.log" <<'EOF'
MirrorSession.swift:146:51: error: cannot find type 'HomeRouteGate' in scope
MirrorRouteOwnerProbe.swift:414:44: error: cannot infer type of closure parameter '_' without a type annotation
EOF
  if compile_log_is_offline_skip "$dir/skip.log"; then
    echo "PASS self-check offline-missing types skip"
  else
    echo "FAIL self-check offline-missing types should skip"
    status=1
  fi
  if compile_log_is_offline_skip "$dir/extra.log"; then
    echo "FAIL self-check unrelated error must not skip"
    status=1
  else
    echo "PASS self-check unrelated error fails"
  fi
  if compile_log_is_offline_skip "$dir/orphan.log"; then
    echo "FAIL self-check unanchored cascade must not skip"
    status=1
  else
    echo "PASS self-check unanchored cascade fails"
  fi
  if compile_log_is_offline_skip "$dir/inference-orphan.log"; then
    echo "FAIL self-check unattributable inference must not skip"
    status=1
  else
    echo "PASS self-check unattributable inference fails"
  fi
  rm -rf "$dir"
  return $status
}

if [[ $LIST_ONLY -eq 1 ]]; then
  printf '%s\n' "${PROBES[@]}"
  exit 0
fi

if [[ $SELF_CHECK -eq 1 ]]; then
  self_check
  exit $?
fi

RUN=()
if [[ ${#SELECTED[@]} -eq 0 ]]; then
  RUN=("${PROBES[@]}")
else
  for wanted in "${SELECTED[@]}"; do
    if ! probe="$(canonical_probe "$wanted")"; then
      echo "run-probes: unknown probe '$wanted' (see --list)" >&2
      exit 2
    fi
    RUN+=("$probe")
  done
fi

SWIFTC="$(command -v swiftc || true)"
if [[ -z "$SWIFTC" ]] && command -v xcrun >/dev/null 2>&1; then
  SWIFTC="$(xcrun --find swiftc 2>/dev/null || true)"
fi
if [[ -z "$SWIFTC" ]]; then
  echo "run-probes: no swiftc found (install the Xcode command line tools)" >&2
  exit 1
fi

if [[ $SOURCES_ONLY -eq 1 ]]; then
  echo "swiftc: $SWIFTC"
  for probe in "${RUN[@]}"; do
    echo "$probe:"
    reason="$(probe_skip_reason "$probe" || true)"
    if [[ -n "$reason" ]]; then
      echo "  SKIP: $reason"
    fi
    if names="$(probe_sources "$probe")"; then
      while IFS= read -r name; do
        [[ -n "$name" ]] && echo "  $IOS_DIR/$name"
      done <<< "$names"
    else
      echo "  (no source list recorded)"
    fi
    echo "  $SCRIPT_DIR/$probe.swift"
  done
  exit 0
fi

TMP_ROOT="${TMPDIR:-/tmp}"
while [[ "$TMP_ROOT" == */ ]]; do TMP_ROOT="${TMP_ROOT%/}"; done
BUILD_DIR="$(mktemp -d "$TMP_ROOT/appshare-mirror-probes.XXXXXX")" || exit 1
cleanup() {
  if [[ $KEEP -eq 1 ]]; then
    printf 'Kept build directory: %s\n' "$BUILD_DIR" >&2
  else
    rm -rf "$BUILD_DIR"
  fi
}
trap cleanup EXIT

FAILED=0
for probe in "${RUN[@]}"; do
  main="$SCRIPT_DIR/$probe.swift"
  sources=()
  names="$(probe_sources "$probe")" || names=""
  while IFS= read -r name; do
    [[ -n "$name" ]] && sources+=("$IOS_DIR/$name")
  done <<< "$names"

  if [[ ${#sources[@]} -eq 0 ]]; then
    echo "SKIP $probe (no source list recorded for this probe)"
    continue
  fi

  binary="$BUILD_DIR/$probe"
  compile_log="$BUILD_DIR/$probe.compile.log"
  run_log="$BUILD_DIR/$probe.run.log"

  if [[ $VERBOSE -eq 1 ]]; then
    printf '+ %s -o %s %s <%d sources>\n' \
      "$SWIFTC" "$binary" "$main" "${#sources[@]}"
  fi

  # The probe main goes first: swiftc stops emitting diagnostics after the
  # first file with errors, and the session sources are expected to have the
  # offline-missing ones. This way the probe's own errors are always in the
  # log the skip classifier reads.
  if ! "$SWIFTC" -o "$binary" "$main" "${sources[@]}" >"$compile_log" 2>&1; then
    reason="$(probe_skip_reason "$probe" || true)"
    if [[ -n "$reason" ]] && compile_log_is_offline_skip "$compile_log"; then
      echo "SKIP $probe ($reason)"
    else
      echo "FAIL $probe (compile)"
      sed 's/^/  /' "$compile_log" >&2
      FAILED=$((FAILED + 1))
    fi
    continue
  fi
  if [[ $VERBOSE -eq 1 ]]; then
    cat "$compile_log" >&2
  fi

  probe_tmp="$(mktemp -d "$BUILD_DIR/tmp-$probe.XXXXXX")"
  if [[ $VERBOSE -eq 1 ]]; then
    TMPDIR="$probe_tmp" "$binary" 2>&1 | tee "$run_log"
    status=${PIPESTATUS[0]}
  else
    TMPDIR="$probe_tmp" "$binary" >"$run_log" 2>&1
    status=$?
  fi

  if [[ $status -ne 0 ]]; then
    echo "FAIL $probe (exit $status)"
    tail -n 20 "$run_log" | sed 's/^/  /' >&2
    FAILED=$((FAILED + 1))
  elif ! grep -Eq '^PASS |PROBE: .*passed' "$run_log"; then
    echo "FAIL $probe (no PASS line)"
    tail -n 20 "$run_log" | sed 's/^/  /' >&2
    FAILED=$((FAILED + 1))
  else
    echo "PASS $probe"
  fi
done

if [[ $FAILED -ne 0 ]]; then
  exit 1
fi
