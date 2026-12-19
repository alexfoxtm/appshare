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
# otherwise from the ios files whose types the probe references. The three
# session probes (MirrorLiveTransport, MirrorOwnedLink, MirrorRouteOwner) reach
# AppShareMirrorView (ExpoModulesCore) and HomeRouteGate (AppShareNetwork), so
# they build as Mac Catalyst binaries - UIKit is available there - against the
# real session sources and the two minimal stubs in tests/stubs/. They are
# SKIPped only when this Mac has no Catalyst SDK. A probe with no recorded
# source list is SKIPped too, so a branch merge never silently disappears from
# the run.

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IOS_DIR="$(cd "$SCRIPT_DIR/../ios" && pwd)"
STUBS_DIR="$SCRIPT_DIR/stubs"

# Mac Catalyst is the only way the session probes can run offline here: it has
# UIKit, which plain macOS lacks. Without its frameworks the probes are skipped,
# never failed.
MAC_SDK="$(xcrun --sdk macosx --show-sdk-path 2>/dev/null || true)"
CATALYST_FRAMEWORKS=""
if [[ -n "$MAC_SDK" && -d "$MAC_SDK/System/iOSSupport/System/Library/Frameworks" ]]; then
  CATALYST_FRAMEWORKS="$MAC_SDK/System/iOSSupport/System/Library/Frameworks"
fi
CATALYST_TARGET="$(uname -m)-apple-ios17.0-macabi"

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
  -h, --help     Show this help.

With no --probe, every probe runs. Each probe gets a fresh TMPDIR; a passing
probe prints:
  PASS <name>
A probe that needs a toolchain this Mac lacks prints:
  SKIP <name> (<reason>)
EOF
}

VERBOSE=0
KEEP=0
LIST_ONLY=0
SOURCES_ONLY=0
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

is_session_probe() {
  case "$1" in
    MirrorLiveTransportProbe|MirrorOwnedLinkProbe|MirrorRouteOwnerProbe|MirrorQualitySettingsProbe|MirrorWindowTitleProbe|MirrorCursorProbe|HomeFileProbe) return 0 ;;
  esac
  return 1
}

# UIKit probes need Mac Catalyst; only the session ones also take the two stubs.
needs_catalyst() {
  is_session_probe "$1" && return 0
  case "$1" in
    MirrorSnapshotCoverProbe|MirrorTextSelectionProbe) return 0 ;;
  esac
  return 1
}

# The MirrorSession closure shared by the three session probes. MirrorAudioEngine
# is needed because Catalyst is `os(iOS)`; MirrorHEVCDecoder and
# MirrorPictureSurface (UIKit) are reached from MirrorLivePictureIngress.
session_sources() {
  printf '%s\n' \
    MirrorTransport.swift \
    MirrorControlConsent.swift \
    MirrorPicturePolicy.swift \
    MirrorGeometry.swift \
    HomeTerminalWire.swift \
    MirrorRemoteLiveness.swift \
    MirrorSlowLink.swift \
    MirrorLiveTransport.swift \
    MirrorAudio.swift \
    MirrorAudioEngine.swift \
    MirrorHostSettings.swift \
    MirrorTextInputFocus.swift \
    MirrorSession.swift \
    MirrorInstalledOpen.swift \
    MirrorPinch.swift \
    MirrorInputMode.swift \
    MirrorSpaces.swift \
    MirrorFocusPolicy.swift \
    MirrorFocusKeyboard.swift \
    MirrorReconnectPolicy.swift \
    MirrorModuleLifecycle.swift \
    MirrorLivePictureIngress.swift \
    MirrorIngressCore.swift \
    MirrorRenderDriver.swift \
    MirrorHEVCDecoder.swift \
    MirrorSnapshotCover.swift \
    MirrorTextSelection.swift \
    MirrorPictureSurface.swift \
    MirrorPictureSuspension.swift \
    MirrorOpeningHold.swift
}

probe_sources() {
  case "$1" in
    HomeTerminalKeysProbe)
      printf '%s\n' HomeTerminalKeys.swift
      ;;
    HomeTerminalWireProbe)
      printf '%s\n' HomeTerminalWire.swift
      ;;
    HomeTerminalSuspensionProbe)
      printf '%s\n' HomeTerminalWire.swift HomeTerminalSuspension.swift
      ;;
    HomeTerminalConfirmationProbe)
      printf '%s\n' HomeTerminalConfirmation.swift
      ;;
    HomeTerminalViewerFocusProbe)
      printf '%s\n' HomeTerminalWire.swift
      ;;
    HomeTerminalReplyProbe)
      printf '%s\n' HomeTerminalWire.swift
      ;;
    HomeTerminalPasteProbe)
      printf '%s\n' HomeTerminalWire.swift HomeTerminalPaste.swift
      ;;
    HomeTerminalHardwareKeysProbe)
      printf '%s\n' HomeTerminalHardwareKeys.swift
      ;;
    HomeTerminalAccessibilityProbe)
      printf '%s\n' HomeTerminalAccessibility.swift
      ;;
    MirrorControlConsentProbe|MirrorPictureIdentityProbe|MirrorSharedWindowWaitProbe)
      printf '%s\n' MirrorControlConsent.swift MirrorSpaces.swift MirrorTransport.swift \
        MirrorPicturePolicy.swift MirrorGeometry.swift
      ;;
    MirrorMatchRequestProbe)
      printf '%s\n' MirrorControlConsent.swift MirrorSpaces.swift MirrorTransport.swift \
        MirrorPicturePolicy.swift MirrorGeometry.swift
      ;;
    MirrorInstalledAppsProbe)
      printf '%s\n' MirrorControlConsent.swift MirrorSpaces.swift MirrorTransport.swift \
        MirrorPicturePolicy.swift MirrorGeometry.swift MirrorInstalledOpen.swift
      ;;
    MirrorFocusKeyboardProbe)
      printf '%s\n' MirrorFocusPolicy.swift MirrorFocusKeyboard.swift
      ;;
    MirrorKeyboardPressesProbe)
      printf '%s\n' MirrorControlConsent.swift MirrorSpaces.swift MirrorTransport.swift \
        MirrorPicturePolicy.swift MirrorGeometry.swift MirrorKeyboardPresses.swift
      ;;
    MirrorCommittedTextProbe)
      printf '%s\n' MirrorControlConsent.swift MirrorSpaces.swift MirrorTransport.swift \
        MirrorPicturePolicy.swift MirrorGeometry.swift
      ;;
    MirrorKeyboardTextProbe)
      printf '%s\n' MirrorControlConsent.swift MirrorSpaces.swift MirrorTransport.swift \
        MirrorPicturePolicy.swift MirrorGeometry.swift MirrorKeyboardText.swift
      ;;
    MirrorGeometryProbe)
      printf '%s\n' MirrorGeometry.swift
      ;;
    MirrorTextInputFocusProbe)
      printf '%s\n' MirrorTextInputFocus.swift
      ;;
    MirrorScreenRateProbe)
      printf '%s\n' MirrorScreenRate.swift
      ;;
    MirrorDropProbe)
      printf '%s\n' MirrorDrop.swift
      ;;
    MirrorZoomProbe)
      printf '%s\n' MirrorGeometry.swift MirrorZoomAnimation.swift
      ;;
    MirrorPinchGestureProbe|MirrorPinchTransformProbe|MirrorBaseScaleProbe|MirrorFocalProbe|MirrorPinchTraceProbe|MirrorDoubleTapProbe|MirrorLiftAskProbe)
      printf '%s\n' MirrorGeometry.swift MirrorPinch.swift
      ;;
    MirrorReconnectPolicyProbe)
      printf '%s\n' MirrorReconnectPolicy.swift MirrorRemoteLiveness.swift
      ;;
    MirrorSlowLinkProbe)
      printf '%s\n' MirrorSlowLink.swift
      ;;
    MirrorAudioCaptureProbe)
      printf '%s\n' MirrorAudio.swift
      ;;
    MirrorPictureSuspensionProbe)
      printf '%s\n' MirrorPictureSuspension.swift
      ;;
    MirrorOpeningHoldProbe)
      printf '%s\n' MirrorOpeningHold.swift
      ;;
    MirrorSnapshotCoverProbe)
      printf '%s\n' MirrorSnapshotCover.swift
      ;;
    MirrorTextSelectionProbe)
      printf '%s\n' MirrorTextSelection.swift
      ;;
    MirrorTrackpadProbe)
      printf '%s\n' MirrorGeometry.swift MirrorInputMode.swift
      ;;
    MirrorCursorShapeProbe)
      printf '%s\n' MirrorControlConsent.swift MirrorSpaces.swift MirrorTransport.swift \
        MirrorPicturePolicy.swift MirrorGeometry.swift
      ;;
    MirrorSpacesProbe)
      printf '%s\n' MirrorSpaces.swift
      ;;
    MirrorTouchFeedbackProbe)
      printf '%s\n' MirrorGeometry.swift MirrorTouchFeedback.swift
      ;;
    MirrorLiveTransportProbe|MirrorOwnedLinkProbe|MirrorRouteOwnerProbe|MirrorQualitySettingsProbe|MirrorWindowTitleProbe|MirrorCursorProbe)
      session_sources
      ;;
    HomeFileProbe)
      printf '%s\n' HomeFileWire.swift HomeFileSession.swift HomeFilePicks.swift
      session_sources
      ;;
    *)
      return 1
      ;;
  esac
}

probe_skip_reason() {
  if needs_catalyst "$1" && [[ -z "$CATALYST_FRAMEWORKS" ]]; then
    printf '%s\n' "no Mac Catalyst SDK in the macOS SDK"
  fi
}

# The two Catalyst stubs stand in for types that need ExpoModulesCore and
# AppShareNetwork. A stub member the real type renamed, retyped or removed would
# let the probes keep testing an old shape and still pass, so every mirrored
# declaration must still appear in the real source. Lines carrying the
# "// stub-only" marker are the stub's own bookkeeping and are not checked.
mirrored_declarations() {
  awk '
    function trim(s) {
      sub(/^[[:space:]]+/, "", s)
      sub(/[[:space:]]+$/, "", s)
      return s
    }
    /\/\/ stub-only/ { next }
    /^[[:space:]]*case / && /:/ { next }
    /^[[:space:]]*(func|enum|struct|case|static let|static var)[[:space:]]/ {
      line = $0
      sub(/[[:space:]]*\{[[:space:]]*\}?[[:space:]]*$/, "", line)
      print trim(line)
      next
    }
    /^[[:space:]]*let [A-Za-z_][A-Za-z0-9_]*:/ { print trim($0) }
  ' "$1"
}

check_stub_drift() {
  local pair stub real line declaration status=0
  for pair in "AppShareMirrorViewStub.swift:AppShareMirrorView.swift" \
    "HomeRouteGateStub.swift:HomeTerminalAdmission.swift"; do
    stub="$STUBS_DIR/${pair%%:*}"
    real="$IOS_DIR/${pair#*:}"
    while IFS= read -r line; do
      declaration="${line#"${line%%[![:space:]]*}"}"
      if ! grep -Fq -- "$declaration" "$real"; then
        echo "FAIL stub drift: ${pair%%:*} mirrors '$declaration', which $real no longer declares" >&2
        status=1
      fi
    done < <(mirrored_declarations "$stub")
  done
  return $status
}

if [[ $LIST_ONLY -eq 1 ]]; then
  printf '%s\n' "${PROBES[@]}"
  exit 0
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
    if is_session_probe "$probe" && [[ -z "$reason" ]]; then
      echo "  $STUBS_DIR/AppShareMirrorViewStub.swift"
      echo "  $STUBS_DIR/HomeRouteGateStub.swift"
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
DRIFT_CHECKED=0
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

  reason="$(probe_skip_reason "$probe" || true)"
  if [[ -n "$reason" ]]; then
    echo "SKIP $probe ($reason)"
    continue
  fi

  flags=()
  if needs_catalyst "$probe"; then
    flags=(-parse-as-library -target "$CATALYST_TARGET" -sdk "$MAC_SDK" \
      -F "$CATALYST_FRAMEWORKS" -swift-version 5)
  fi
  if is_session_probe "$probe"; then
    if [[ $DRIFT_CHECKED -eq 0 ]]; then
      if ! check_stub_drift; then
        FAILED=$((FAILED + 1))
        continue
      fi
      DRIFT_CHECKED=1
    fi
    sources=("$STUBS_DIR/AppShareMirrorViewStub.swift" \
      "$STUBS_DIR/HomeRouteGateStub.swift" "${sources[@]}")
  fi

  binary="$BUILD_DIR/$probe"
  compile_log="$BUILD_DIR/$probe.compile.log"
  run_log="$BUILD_DIR/$probe.run.log"

  if [[ $VERBOSE -eq 1 ]]; then
    printf '+ %s %s -o %s %s <%d sources>\n' \
      "$SWIFTC" "${flags[*]+"${flags[*]}"}" "$binary" "$main" "${#sources[@]}"
  fi

  if ! "$SWIFTC" ${flags[@]+"${flags[@]}"} -o "$binary" "$main" "${sources[@]}" >"$compile_log" 2>&1; then
    echo "FAIL $probe (compile)"
    sed 's/^/  /' "$compile_log" >&2
    FAILED=$((FAILED + 1))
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
