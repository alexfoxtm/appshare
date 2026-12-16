set -eu
source .mac363/env.sh
cd "$area/work/vendor/sill"
swiftc -parse-as-library -package-name sill -target arm64-apple-macosx14.0 -typecheck -module-name SillHostCore -I "$area/modules" -Xcc "-fmodule-map-file=$area/modules/ScopedKeyboardBridge.modulemap" -Xcc "-fmodule-map-file=$area/modules/MacTerminalBridge.modulemap" -Xcc "-fmodule-map-file=$area/modules/ApprovalXPC.modulemap" $(find Sources/SillHost -name '*.swift')
echo SillHostCore-typecheck-passed
