#!/bin/bash
# Builds the pacing harness's two hosts (run.sh's first step; see its header): BASE's
# Sources/SillHost/StreamServer.swift and the working tree's, each with the neighbours it compiles
# with, its own Sources/StreamProtocol and Scripts/pacing/main.swift (the fake encoder), as two
# throwaway SwiftPM packages under .build/pacing/{base,new} (git-ignored). Both harness copies
# get the same queue telemetry. A file is rewritten only when it changed, so a second build is
# quick. Refuses a binary that links VideoToolbox, ScreenCaptureKit, CoreMedia or AVFoundation: the
# harness never touches the Mac's encoder.
#   Scripts/pacing/build.sh [BASE]     BASE: a commit, branch or tag (default origin/main)
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
out="${PACING_OUT:-$root/.build/pacing}"
base="${1:-origin/main}"
cd "$root"
prefix="$(git rev-parse --show-prefix)"
git rev-parse --verify --quiet "$base^{commit}" > /dev/null || { echo "build.sh: no commit '$base'" >&2; exit 2; }

# StreamServer.swift and what it compiles with (a file BASE lacks is left out; if StreamServer
# needed it, the build says so). Since pairing at home (PR #37) StreamServer's TLS home door is a
# `Door`, which brings DoorPolicy, HostIdentity's trust snapshot, CableLink and PairingWindow's
# AskLimits; the harness never builds one (its own door serves every session). Since away from home
# (PR #39) it judges each device's link (LinkJudge). Since a revoked session's receive loop hands on
# only what lets go of a key or a button (security scan finding 10), it reads RevokedInput (KeyStrokes).
# Since the host-approved Virtual Desktop it compares each verified-surface frame's sample and
# stamps each input with what admitted it (VirtualDesktopMode, which reads StreamRate and DisplayTopology).
host_files=(StreamServer CableLink ClientLink DeviceGate Door DoorPolicy FileTransferCreditPolicy FramePacing HostIdentity HostLog InterfaceSnapshot KeyStrokes
            LinkJudge LockPolicy OriginPolicy PairingWindow PointerControl PointerWatch RefusalSummary ScreenSignInPolicy ScreenSignInScreen ScreenSignInService ScopedPublication Stats
            VirtualDesktopMode StreamRate DisplayTopology)
# The Mac's sound (docs/audio-plan.md H6): where a side has these, they are compiled in with SILL_AUDIO
# defined, and main.swift's --audio runs the test tone through the real pipeline and send path. A side
# with Sources/SillAudio (the sound's code both apps share: the encoder and the packetizer among it) has
# the second list, and SillAudio whole as a target of its own, as in the real package.
audio_files=(AudioPipeline AudioPacketizer AudioEncoder SyntheticAudio TestTone)
audio_files_lib=(AudioPipeline AudioSourceRule SyntheticAudio TestTone)

# put DEST: stdin to DEST, only if it differs.
put() {
    local dest="$1" tmp
    tmp="$(mktemp "$out/.put.XXXXXX")"
    cat > "$tmp"
    if cmp -s "$tmp" "$dest" 2> /dev/null; then rm -f "$tmp"; else mkdir -p "$(dirname "$dest")"; mv "$tmp" "$dest"; fi
}

# side NAME REF: the package for REF ("" = the working tree).
side() {
    local name="$1" ref="$2" pkg="$out/$1" f keep=() sound=1 lib=0
    mkdir -p "$pkg/Sources/StreamProtocol" "$pkg/Sources/Harness"
    if [ -z "$ref" ]; then [ -d Sources/SillAudio ] && lib=1
    else git cat-file -e "$ref:${prefix}Sources/SillAudio" 2> /dev/null && lib=1; fi
    local sound_files=("${audio_files[@]}")
    [ "$lib" = 1 ] && sound_files=("${audio_files_lib[@]}")
    for f in "${sound_files[@]}"; do
        if [ -z "$ref" ]; then [ -f "Sources/SillHost/$f.swift" ] || sound=0
        else git cat-file -e "$ref:${prefix}Sources/SillHost/$f.swift" 2> /dev/null || sound=0; fi
    done
    [ "$sound" = 1 ] || lib=0
    # StreamProtocol, whole, and SillAudio, whole, where the sound is compiled in from it.
    local libs=(StreamProtocol) dir
    [ "$lib" = 1 ] && libs+=(SillAudio)
    for dir in "${libs[@]}"; do
        mkdir -p "$pkg/Sources/$dir"
        if [ -z "$ref" ]; then
            for f in "Sources/$dir"/*.swift; do put "$pkg/$f" < "$f"; keep+=("$pkg/$f"); done
        else
            while IFS= read -r f; do
                case "$f" in *.swift) git show "$ref:$prefix$f" | put "$pkg/$f"; keep+=("$pkg/$f") ;; esac
            done < <(git ls-tree --name-only "$ref" "Sources/$dir/")
        fi
    done
    local files=("${host_files[@]}") server_md5 instrumented
    [ "$sound" = 1 ] && files+=("${sound_files[@]}")
    for f in "${files[@]}"; do
        local src="Sources/SillHost/$f.swift" dest="$pkg/Sources/Harness/$f.swift"
        local input="$dest"
        if [ "$f" = StreamServer ]; then input="$pkg/StreamServer.uninstrumented"; fi
        if [ -z "$ref" ]; then
            [ -f "$src" ] || continue
            put "$input" < "$src"
        else
            git cat-file -e "$ref:$prefix$src" 2> /dev/null || continue
            git show "$ref:$prefix$src" | put "$input"
        fi
        if [ "$f" = StreamServer ]; then
            server_md5="$(md5 -q "$input")"
            python3 "$here/instrument.py" < "$input" | put "$dest"
            instrumented=yes
            if cmp -s "$input" "$dest"; then instrumented=no; fi
        fi
        keep+=("$dest")
    done
    printf '%s\n' "$server_md5" | put "$pkg/stream-server.md5"
    printf '%s\n' "$instrumented" | put "$pkg/queue-instrumented.txt"
    echo "    $name queue telemetry: $instrumented"
    if [ "$name" = new ] && ! cmp -s "$out/base/queue-instrumented.txt" "$pkg/queue-instrumented.txt"; then
        echo "build.sh: queue telemetry differs between base and new; refusing the comparison" >&2
        exit 1
    fi
    put "$pkg/Sources/Harness/main.swift" < "$here/main.swift"
    keep+=("$pkg/Sources/Harness/main.swift")
    # A StreamServer from before pairing at home (PR #37) serves a session as `serve(_:route:)`, its
    # home route without a peer; main.swift calls whichever this side's has. One that judges each
    # device's link (LinkJudge, away from home, PR #39) has onClientLinkChanged: main.swift's Link
    # lines compile under LINK_JUDGE (summarize.py reads the new build's). One with the sound's files
    # compiles them under SILL_AUDIO.
    local defines="" settings=""
    if ! grep -q 'func serve(_ connection: NWConnection, route: ClientRoute, hello: Hello?' "$pkg/Sources/Harness/StreamServer.swift"; then
        defines='.define("PACING_SERVE_BEFORE_HOME_PAIRING")'
    fi
    if grep -q 'func serve(_ connection: NWConnection, route: ClientRoute, hello: Hello?, pairedAt:' "$pkg/Sources/Harness/StreamServer.swift"; then
        defines="${defines:+$defines, }.define(\"PACING_PAIRING_TIMESTAMP\")"
    fi
    if grep -q 'var onClientLinkChanged' "$pkg/Sources/Harness/StreamServer.swift"; then
        defines="${defines:+$defines, }.define(\"LINK_JUDGE\")"
    fi
    if grep -q 'func configureAwayVideo' "$pkg/Sources/Harness/StreamServer.swift"; then
        defines="${defines:+$defines, }.define(\"FOLLOW_TARGETS\")"
    fi
    if [ "$sound" = 1 ]; then defines="${defines:+$defines, }.define(\"SILL_AUDIO\")"; fi
    if [ -n "$defines" ]; then settings=", swiftSettings: [$defines]"; fi
    local targets='        .target(name: "StreamProtocol"),' deps='"StreamProtocol"'
    if [ "$lib" = 1 ]; then
        targets="$targets
        .target(name: \"SillAudio\"),"
        deps='"StreamProtocol", "SillAudio"'
    fi
    put "$pkg/Package.swift" <<SWIFT
// swift-tools-version:5.9
// Generated by Scripts/pacing/build.sh: the pacing harness's host. Named "sill" like the real
// package, so the host files' \`package\` access compiles unchanged.
import PackageDescription
let package = Package(
    name: "sill",
    platforms: [.macOS(.v14)],
    targets: [
$targets
        .executableTarget(name: "Harness", dependencies: [$deps]$settings),
    ]
)
SWIFT
    # Whatever an earlier build left that this one does not have.
    while IFS= read -r f; do
        local k found=0
        for k in "${keep[@]}"; do [ "$k" = "$f" ] && found=1 && break; done
        [ "$found" = 1 ] || rm -f "$f"
    done < <(find "$pkg/Sources" -name '*.swift')
    echo "==> $name: StreamServer.swift of ${ref:-the working tree} (md5 $server_md5)$([ "$sound" = 1 ] && echo ", with the sound")$([ "$lib" = 1 ] && echo " (SillAudio)")"
    if ! swift build -c release --package-path "$pkg" > "$out/$name-build.log" 2>&1; then
        grep -E 'error:' "$out/$name-build.log" | head -20 >&2 || true
        echo "build.sh: the $name harness did not build; the log is $out/$name-build.log" >&2
        exit 1
    fi
    local bin="$pkg/.build/release/Harness"
    if otool -L "$bin" | grep -Eq 'VideoToolbox|ScreenCaptureKit|CoreMedia|AVFoundation'; then
        echo "build.sh: $bin links a media framework; refusing it" >&2
        rm -f "$bin"
        exit 1
    fi
    echo "    $bin"
}

mkdir -p "$out"
side base "$base"
side new ""
