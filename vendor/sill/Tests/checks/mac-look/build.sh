#!/bin/bash
# usage: build.sh ROOT OUT
# Builds the Mac app's own targets as SwiftPM does (each target its own module, the C targets
# linked in), then compiles SillMenuBar's sources with this check's main.swift into it: the
# views are drawn as the app builds them, with no app bundle, no server and no window.
set -euo pipefail
root="$1"; out="$2"
tree="$out/tree"; mods="$out/mods"; objs="$out/objs"
rm -rf "$tree" "$mods" "$objs"
mkdir -p "$tree" "$mods" "$objs"
network="$root/.appshare-network/CAppShareNetwork.xcframework/macos-arm64_x86_64"
target="$(uname -m)-apple-macosx14.0"
flags=(-Onone -package-name sill -target "$target" -I "$mods" -I "$network/Headers")

# The C target ApprovalXPC, as SwiftPM would show it: its header as a module, its sources as objects.
mkdir -p "$tree/approvalxpc"
cp "$root/Sources/ApprovalXPC/include/ApprovalXPC.h" "$root/Sources/pam_appshare/"*.h "$tree/approvalxpc/"
cat > "$tree/approvalxpc/module.modulemap" <<'MM'
module ApprovalXPC {
    header "ApprovalXPC.h"
    export *
}
MM
clang -c -O0 -I "$tree/approvalxpc" "$root/Sources/ApprovalXPC/approval_xpc.c" -o "$objs/approval_xpc.o"
clang -c -O0 -I "$tree/approvalxpc" "$root/Sources/pam_appshare/approval_verify.c" -o "$objs/approval_verify.o"
clang -c -O0 -I "$tree/approvalxpc" "$root/Sources/pam_appshare/approval_codec.c" -o "$objs/approval_codec.o"
flags+=(-Xcc -I"$tree/approvalxpc")

# The C targets ScopedKeyboardBridge and MacTerminalBridge: their headers as modules, their
# sources as objects.
for c in ScopedKeyboardBridge MacTerminalBridge; do
    mkdir -p "$tree/$c"
    cp "$root/Sources/$c/include/"*.h "$tree/$c/"
    printf 'module %s {\n    header "%s.h"\n    export *\n}\n' "$c" "$c" > "$tree/$c/module.modulemap"
    clang -c -O0 -I "$tree/$c" "$root/Sources/$c/$c.c" -o "$objs/$c.o"
    flags+=(-Xcc -I"$tree/$c")
done

# Library targets in dependency order (Package.swift). Each becomes $mods/<name>.swiftmodule and
# $objs/lib<name>.a.
module() {
    local name="$1"; shift
    echo "== $name"
    swiftc "${flags[@]}" -module-name "$name" -parse-as-library -wmo \
        -emit-module -emit-module-path "$mods/$name.swiftmodule" \
        -emit-library -static -o "$objs/lib$name.a" "$@"
}
srcs() { local dir="$1"; shift; find "$root/Sources/$dir" -name '*.swift' | sort; }

module StreamProtocol $(srcs StreamProtocol)
module SillAudio $(srcs SillAudio)
module AppShareNetwork $(srcs AppShareNetwork)
module SignInVerifierCore $(srcs SignInVerifierCore)
module ApprovalCore $(srcs ApprovalCore)
module SillHostCore $(srcs SillHost)
module IPadRefresh $(srcs IPadRefresh)

# SillMenuBar is an executable target: its sources and the harness's main.swift in one module.
echo "== SillMenuBar + main"
swiftc "${flags[@]}" -module-name SillMenuBar \
    $(srcs SillMenuBar | grep -v '/main\.swift$') \
    "$(dirname "$0")/main.swift" \
    "$objs/libSillHostCore.a" "$objs/libStreamProtocol.a" "$objs/libSillAudio.a" \
    "$objs/libSignInVerifierCore.a" "$objs/libApprovalCore.a" "$objs/libAppShareNetwork.a" "$objs/libIPadRefresh.a" \
    "$objs/ScopedKeyboardBridge.o" "$objs/MacTerminalBridge.o" \
    "$objs/approval_xpc.o" "$objs/approval_verify.o" "$objs/approval_codec.o" -L "$network" -lCAppShareNetwork \
    -o "$out/check"
