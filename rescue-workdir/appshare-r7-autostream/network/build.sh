#!/bin/bash
set -euo pipefail

invocation_dir="$PWD"
source_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$source_dir"
cache_root="${APPSHARE_NETWORK_CACHE:-$HOME/orca/tmp/appshare-network}"
tags=ts_omit_logtail,ts_omit_portmapper
android_ndk_version=29.0.14206865

# Ignore per-user Go build overrides so each slice has its intended target and dependencies.
export GOENV=off GOFLAGS='' GOWORK=off GOTOOLCHAIN=local GOEXPERIMENT='' CGO_ENABLED=1 ZERO_AR_DATE=1
export GOAMD64=v1 GOARM64=v8.0
unset CGO_CFLAGS CGO_CPPFLAGS CGO_CXXFLAGS CGO_FFLAGS CGO_LDFLAGS

go_binary=""
# A GUI-launched build can have an executable Go for a different host architecture first on PATH.
while IFS= read -r candidate; do
    if go_version="$("$candidate" version 2>/dev/null)"; then
        go_binary="$candidate"
        break
    fi
done < <(type -aP go)
if [[ -z "$go_binary" ]]; then
    echo "Install a runnable Go toolchain (see network/go.mod) and put it on PATH." >&2
    exit 2
fi

usage() {
    echo "Usage: $0 apple | android <generated-output-directory>" >&2
    exit 2
}

mode="${1:-}"
host_os="$(uname -s)"
case "$mode" in
    apple)
        [[ $# == 1 ]] || usage
        toolchain_id="$(xcodebuild -version)"
        ;;
    android)
        [[ $# == 2 ]] || usage
        android_output="$2"
        [[ "$android_output" == /* ]] || android_output="$invocation_dir/$android_output"
        ndk="${ANDROID_NDK_HOME:-${ANDROID_SDK_ROOT:-${ANDROID_HOME:-}}/ndk/$android_ndk_version}"
        case "$host_os" in
            Darwin) toolchain="$ndk/toolchains/llvm/prebuilt/darwin-x86_64" ;;
            Linux) toolchain="$ndk/toolchains/llvm/prebuilt/linux-x86_64" ;;
            *) echo "Android network builds require macOS or Linux." >&2; exit 2 ;;
        esac
        if [[ ! -x "$toolchain/bin/aarch64-linux-android30-clang" ]]; then
            echo "Install Android NDK $android_ndk_version and set ANDROID_NDK_HOME or ANDROID_HOME." >&2
            exit 2
        fi
        toolchain_id="$(cat "$ndk/source.properties"; "$toolchain/bin/clang" --version)"
        ;;
    *) usage ;;
esac

fingerprint() {
    {
        printf '%s\n' "$mode" "$go_version" "$toolchain_id"
        find . -type f ! -name '*_test.go' \
            \( -name '*.go' -o -name '*.c' -o -name '*.h' -o -name module.modulemap \) -print \
            | LC_ALL=C sort | while IFS= read -r file; do
            shasum -a 256 "$file"
        done
        shasum -a 256 build.sh go.mod go.sum
    } | shasum -a 256 | cut -d ' ' -f 1
}

key="$(fingerprint)"
mkdir -p "$cache_root"
cache_root="$(cd "$cache_root" && pwd)"
cached="$cache_root/$key"

stage=""
link_stage=""
cleanup() {
    [[ -z "$stage" ]] || rm -rf "$stage"
    [[ -z "$link_stage" ]] || rm -rf "$link_stage"
}
trap cleanup EXIT

replace_link() {
    if [[ "$host_os" == Darwin ]]; then
        mv -fh "$1" "$2"
    else
        mv -fT "$1" "$2"
    fi
}

build_slice() {
    local os="$1" arch="$2" compiler="$3" buildmode="$4" output="$5"
    mkdir -p "$(dirname "$output")"
    GOOS="$os" GOARCH="$arch" CC="$compiler" \
        "$go_binary" build -mod=readonly -trimpath -buildvcs=false -tags "$tags" \
            -buildmode="$buildmode" -ldflags="-s -w" -o "$output" ./bridge
    GOOS="$os" GOARCH="$arch" CC="$compiler" \
        "$go_binary" list -mod=readonly -deps -tags "$tags" \
            -f '{{with .Module}}{{if not .Main}}{{.Path}}{{"\t"}}{{.Version}}{{"\t"}}{{.Dir}}{{end}}{{end}}' \
            ./bridge >> "$stage/modules"
}

apple_slice() {
    local sdk="$1" arch="$2" os="$3" target="$4" output="$5"
    local clang sysroot
    clang="$(xcrun --sdk "$sdk" --find clang)"
    sysroot="$(xcrun --sdk "$sdk" --show-sdk-path)"
    build_slice "$os" "$arch" "\"$clang\" -isysroot \"$sysroot\" -target $target" c-archive "$output"
}

notice_paths() {
    find "$1" -type f \( -name 'LICENSE*' -o -name 'LICENCE*' -o -name 'COPYING*' \
        -o -name 'NOTICE*' -o -name 'PATENTS*' \) -print | LC_ALL=C sort
}

write_notices() {
    printf 'AppShare embedded network dependencies\n\n'
    printf '%s\n\n' "$go_version"
    local goroot license
    goroot="$("$go_binary" env GOROOT)"
    license="$goroot/LICENSE"
    # Homebrew keeps the license one level above the toolchain's libexec directory.
    [[ -f "$license" ]] || license="$goroot/../LICENSE"
    cat "$license"
    if [[ -f "$goroot/PATENTS" ]]; then
        printf '\n\nPATENTS\n\n'
        cat "$goroot/PATENTS"
    fi
    if [[ -d "$goroot/src/vendor" ]]; then
        printf '\n\nGo toolchain vendored sources\n'
        while IFS= read -r notice; do
            printf '\n%s\n\n' "${notice#"$goroot/src/vendor/"}"
            cat "$notice"
        done < <(notice_paths "$goroot/src/vendor")
    fi
    LC_ALL=C sort -u "$stage/modules" | while IFS=$'\t' read -r module version dir; do
        [[ -n "$module" ]] || continue
        printf '\n\n%s %s\n' "$module" "$version"
        local found=false notice
        while IFS= read -r notice; do
            printf '\n%s\n\n' "${notice#"$dir/"}"
            cat "$notice"
            found=true
        done < <(notice_paths "$dir")
        if [[ "$found" == false ]]; then
            echo "Missing license notice for $module $version" >&2
            return 1
        fi
    done
}

if [[ ! -f "$cached/NetworkNotices.txt" ]]; then
    stage="$(mktemp -d "$cache_root/build.XXXXXX")"
    mkdir "$stage/output"
    if [[ "$mode" == apple ]]; then
        apple_slice macosx arm64 darwin arm64-apple-macos14.0 "$stage/mac-arm64/libCAppShareNetwork.a"
        apple_slice macosx amd64 darwin x86_64-apple-macos14.0 "$stage/mac-x86_64/libCAppShareNetwork.a"
        apple_slice iphoneos arm64 ios arm64-apple-ios17.0 "$stage/ios/libCAppShareNetwork.a"
        apple_slice iphonesimulator arm64 ios arm64-apple-ios17.0-simulator "$stage/sim-arm64/libCAppShareNetwork.a"
        apple_slice iphonesimulator amd64 ios x86_64-apple-ios17.0-simulator "$stage/sim-x86_64/libCAppShareNetwork.a"
        mkdir "$stage/mac" "$stage/sim"
        xcrun lipo -create "$stage"/mac-*/libCAppShareNetwork.a -output "$stage/mac/libCAppShareNetwork.a"
        xcrun lipo -create "$stage"/sim-*/libCAppShareNetwork.a -output "$stage/sim/libCAppShareNetwork.a"
        xcodebuild -create-xcframework \
            -library "$stage/mac/libCAppShareNetwork.a" -headers "$source_dir/bridge/include" \
            -library "$stage/ios/libCAppShareNetwork.a" -headers "$source_dir/bridge/include" \
            -library "$stage/sim/libCAppShareNetwork.a" -headers "$source_dir/bridge/include" \
            -output "$stage/output/CAppShareNetwork.xcframework" >&2
    else
        build_slice android arm64 "\"$toolchain/bin/aarch64-linux-android30-clang\"" c-shared \
            "$stage/lib/arm64-v8a/libappshare_net.so"
        build_slice android amd64 "\"$toolchain/bin/x86_64-linux-android30-clang\"" c-shared \
            "$stage/lib/x86_64/libappshare_net.so"
        for abi in arm64-v8a x86_64; do
            mkdir -p "$stage/output/jniLibs/$abi"
            mv "$stage/lib/$abi/libappshare_net.so" "$stage/output/jniLibs/$abi/"
        done
    fi
    "$go_binary" mod verify >&2
    write_notices > "$stage/output/NetworkNotices.txt"
    if [[ "$(fingerprint)" != "$key" ]]; then
        echo "Embedded network sources changed during the build. Run the build again." >&2
        exit 1
    fi
    if [[ ! -f "$cached/NetworkNotices.txt" ]]; then
        ln -s "$stage/output" "$stage/publish"
        replace_link "$stage/publish" "$cached"
        rm -rf "${stage:?}"/{mac*,ios,sim*,lib,modules}
        stage=""
    fi
fi

if [[ "$mode" == apple ]]; then
    package_dir="$source_dir/../vendor/sill"
    mkdir -p "$package_dir/.build"
    link_stage="$(mktemp -d "$package_dir/.build/embedded.XXXXXX")"
    ln -s "$cached" "$link_stage/embedded"
    cp "$cached/NetworkNotices.txt" "$link_stage/NetworkNotices.txt"
    mv -f "$link_stage/NetworkNotices.txt" "$package_dir/Sources/AppShareNetwork/NetworkNotices.txt"
    replace_link "$link_stage/embedded" "$package_dir/.appshare-network"
else
    mkdir -p "$android_output/assets"
    cp -R "$cached/jniLibs" "$android_output/"
    cp "$cached/NetworkNotices.txt" "$android_output/assets/"
fi
