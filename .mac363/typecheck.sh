set -eu
source .mac363/env.sh
cd "$area/work/vendor/sill"
mkdir -p "$area/modules"
for name in ScopedKeyboardBridge MacTerminalBridge ApprovalXPC; do
  printf 'module %s { header "%s/Sources/%s/include/%s.h" export * }\n' "$name" "$PWD" "$name" "$name" > "$area/modules/$name.modulemap"
done
for name in SignInVerifierCore SillAudio ApprovalCore StreamProtocol; do
  swiftc -parse-as-library -package-name sill -target arm64-apple-macosx14.0 -emit-module -module-name "$name" -emit-module-path "$area/modules/$name.swiftmodule" $(find "Sources/$name" -name '*.swift')
done
echo dependent-modules-built
