# Build AppShare Home for iOS and Android

These steps describe unsigned Release builds of AppShare Home. Build 333 used preinstalled dependencies and verified engine files. A clean install of the dependencies and byte-for-byte regeneration of the engine have not been verified. Signing, installation and device checks follow packaging.

## Local release entry point

Use `./scripts/appshare-home-release.sh ios --plan REVIEWED_COMMIT BUILD_NUMBER`
(or `android`) to identify the exact inputs without changing anything. Use
`--preflight` for tools and platform inputs and `--build` only after an
approved source/build number and engine input are available. Run this shell
entry directly (or use the Mac `appshare-build mobile` command), rather than
a package-manager script: pnpm may perform policy-driven dependency work before
launching even a plan subcommand. Do not disable those supply-chain checks.
For iOS, pass
`APPSHARE_POD_LOCK` and its approved `APPSHARE_POD_LOCK_SHA256`; the runner
uses `pod install --deployment` without accepting lock drift. Android can use
`APPSHARE_OFFLINE=1` with populated package/Gradle caches.

The runner stages a **local, unsigned** package and basic package receipt under
`APPSHARE_ARTIFACTS_DIR` (otherwise the AppShare artifacts directory in
Application Support). It never installs, signs, pushes, or launches EAS.
Independent package inspection and a device pass remain separate.

## Optional version matrix preflight

`--preflight` accepts an optional dry-run version matrix. Set
`APPSHARE_VERSION_MATRIX` to the absolute path of a release metadata JSON and the
preflight runs the [matrix checker](../../scripts/check-release-version-matrix.py)
before it checks the other inputs:

```sh
APPSHARE_VERSION_MATRIX="$HOME_RELEASE/version-matrix.json" \
  ./scripts/appshare-home-release.sh ios --preflight "$REVIEWED_COMMIT" "$BUILD_NUMBER"
```

Without the variable the preflight is unchanged and no metadata is required.
The checker reads only the metadata file: it never builds, stages, installs,
signs, pushes, tags, or reserves a version. It prints the whole matrix and then
the first failure, and the preflight refuses to continue on any failure.

The metadata declares the shipped platforms and one target per shipped target,
so a partial rollout cannot pass. Every target must share one public version and
one commit, native counters must be distinct and increase per platform, artifact
digests must match their expected value and be unique, and each signing identity
must match its expected value. An optional `previousCounters` object holds the
last shipped counter per platform.

Start from [the AppShare Home example](../../scripts/fixtures/appshare-home/version-matrix.example.json),
which lists the real targets `mac`, `ipad`, `iphone` and `galaxy` with synthetic
values, and replace the version, commit, counters, digests and signing
identities with the values for the release. Each target carries `platform`,
`target`, `publicVersion`, `nativeCounter`, `commit`, `artifactDigest`,
`expectedArtifactDigest`, `signingIdentity` and `expectedSigningIdentity`.

After changing the gate, run `python3 scripts/test-appshare-home-release.py` and
`python3 scripts/test-check-release-version-matrix.py`.

## Prepare the source

Create a clean export of the exact reviewed commit for each platform. The export
script creates a private scratch directory, records commit/tree and lock input,
and excludes the independent `.repos` reference trees used for research. It
does not read your dirty worktree, install dependencies or invoke a build.
Expo prebuild replaces generated projects **in that export only**. Keep local
environment files out because the
[configuration loader](../../scripts/lib/public-config.ts) reads them independently
of Expo. Run the following from the mobile repository root:

```sh
set -e
export HOME_RECIPE="$(pwd -P)"
export ROOT="$("$HOME_RECIPE/scripts/appshare-home-export.sh" "${REVIEWED_COMMIT:?}")"
cd "$ROOT"
```

After native verification, copy the inspected app or APK, its package digest,
maps/symbols, tool versions, and checks to an artifact location outside the
export. Verify the copy before discarding only that specific private
`appshare-home.*` directory. Retain the last known-good signed package and
its associated input manifest. Keep recovery data and validated offline donor
caches outside this scratch path.

Use Node 26.14.0, pnpm 12.26.0 and Vite+. Install the full workspace including development dependencies. Run the install again after editing a local module’s TypeScript because Metro can resolve a pnpm copy while the native build uses the checkout.

```sh
test "$(node --version)" = v26.14.0
test "$(pnpm --version)" = 12.26.0
vp i --frozen-lockfile
cmp pnpm-lock.yaml ../source.lock
export ROOT="$(pwd -P)"
export APP_VARIANT=production NODE_ENV=production APPSHARE_HOME_PAIRING=1
export BROWSERSLIST_ROOT_PATH="$ROOT" EXPO_NO_DOTENV=1
```

Set `ENGINE` to the absolute path of the directory containing the verified `apple/` and `android/` inputs. Keep it outside the checkout. Set `BUILD_NUMBER` to a newly reserved positive integer for the target platform using `scripts/next-build-number.py` in the Mac host repository. The counter names are `ipad` for the shared iPhone and iPad build, and `android` for Galaxy. Preserve that counter across checkouts.

## Supply the embedded Go engine

The [Network module](../../apps/mobile/modules/appshare-network) pins the binary inputs. Apple needs the entire `CAppShareNetwork.xcframework` and adjacent `NetworkNotices.txt`. Android requires both `jniLibs/{arm64-v8a,x86_64}/libappshare_net.so` slices and `assets/NetworkNotices.txt`, even when packaging only arm64.

To regenerate them, use the matching AppShare **Mac host** repository and its `network/go.mod`, `go.sum` and `network/build.sh`. The reference toolchain used Go 1.27.5, Xcode 27.2 and Android NDK 29.0.14206865. Use a fresh output directory and set `APPSHARE_NETWORK_CACHE` to a fresh path to avoid reusing the host cache. The host and mobile Apple frameworks have separate digests. From the host repository root, run `./network/build.sh apple` and copy the contents of `vendor/sill/.appshare-network/` into `$ENGINE/apple/`, following the directory link. Run `./network/build.sh android "$ENGINE/android"`. Verify both outputs with the checks below. A mismatch requires investigating the toolchain, source or notices before changing any pins.

## iPhone and iPad

Use Xcode with the iPhoneOS SDK and CocoaPods. The deployment target is iOS 18. Keep the standard production configuration. Provision the framework before installing Pods so the Network pod includes its notice.

```sh
(
  set -e
  cd apps/mobile
  ./modules/appshare-network/ios/provision-network-artifact.sh "${ENGINE:?}/apple"
  node ./node_modules/expo/bin/cli prebuild --clean --no-install --platform ios
  cd ios
  pod install
  python3 "$HOME_RECIPE/scripts/appshare-home-package-input.py" ios "${BUILD_NUMBER:?}" --generated-checkout "$ROOT"
  xcodebuild -workspace AppShare.xcworkspace -scheme AppShare \
    -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
    -derivedDataPath "$ROOT/.build/ios" ARCHS=arm64 \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
)
```

Inspect `.build/ios/Build/Products/Release-iphoneos/AppShare.app`. Verify the reserved version, `dev.appshare.ipad`, the three enabled flags `AppShareHomePairingEnabled`, `AppSharePairingEnabled` and `AppShareMirrorLiveEnabled`, the Hermes bundle and the exact Apple notice.

- If the bridge reports `bridge-unavailable`, verify the staged framework and rerun Pod installation. Check that the generated provider registers Network and Mirror once each and that Expo generated the orientation handler in SceneDelegate.
- For missing Ghostty headers, check the AppShareMirror dependency on T3TerminalNative and the framework header paths in both Pods configurations. If ExpoModulesJSI reports stale slice paths, regenerate its native output in this checkout. Avoid reusing Pods or DerivedData from another path.
- If the Pods resource script fails on an unused `xcrun --find actool` lookup, check whether the asset list is empty. In a generated script with that issue, test for a nonempty `XCASSET_FILES` before the lookup. Keep real asset compilation errors fatal.

### iOS icon opacity

`apps/mobile/app.config.ts` keeps `ios.icon` on the Icon Composer
(`assets/*/app-icon.icon`) projects, while the generic `icon` falls back to
the `assets/*/appshare-ios-1024.png` exports. If `ios.icon` were ever dropped,
the asset catalog would validate the fallback PNG, and Apple rejects app
icons with an alpha channel — so the tracked iOS exports (and their
byte-identical `appshare-macos-1024.png` / `appshare-universal-1024.png`
siblings) are stored as opaque 8-bit RGB (PNG color type 2). The
`export-brand-icons` task re-emits RGBA from Icon Composer, so re-strip alpha
after regenerating and re-run this check, which needs only the standard
library:

```sh
python3 - <<'EOF'
import glob
paths = sorted(glob.glob('assets/*/appshare-ios-1024.png'))
assert len(paths) == 3, paths
for path in paths:
    with open(path, 'rb') as handle:
        header = handle.read(26)
    color_type = header[25]
    assert header[:8] == b'\x89PNG\r\n\x1a\n' and header[12:16] == b'IHDR', path
    assert color_type == 2, f'{path} must be opaque RGB (color type 2), found {color_type}'
    print(f'{path}: opaque RGB (color type 2)')
EOF
```

## Galaxy arm64

Use JDK 17, Android SDK tools, the NDK selected by the generated Android project, CMake 3.22.1 and the Gradle wrapper. Home sets the effective minimum API to 34. Run from a physical path and keep both Home flags set through Gradle. The [Home plugin](../../apps/mobile/plugins/withAppShareHomeAndroid.cjs) requires an explicit Release task and matching settings.

```sh
export APPSHARE_HOME_MIRROR=1 APPSHARE_NETWORK_LIBS_MODE=required
export APPSHARE_NETWORK_LIBS="${ENGINE:?}/android"
(
  set -e
  cd "$APPSHARE_NETWORK_LIBS"
  shasum -a 256 -c "$ROOT/apps/mobile/modules/appshare-network/android/network-libs.sha256"
)
```

Stop on any mismatch. The terminal CMake target expects a separate include directory. Populate it from the tracked Apple headers in the fresh checkout. The Android shared libraries are already tracked. The vendored revision is recorded in [the terminal notices](../../apps/mobile/modules/t3-terminal/THIRD_PARTY_NOTICES.md).

```sh
(
  set -e
  mkdir -p native/libghostty-vt/include
  cp -R apps/mobile/modules/t3-terminal/Vendor/libghostty-vt/ghostty-vt.xcframework/ios-arm64/Headers/ghostty \
    native/libghostty-vt/include/
  cd apps/mobile
  node ./node_modules/expo/bin/cli prebuild --clean --no-install --platform android
)
```

Before assembly, apply the version and unsigned settings to the clean generated
project. The helper verifies the exact expected template and refuses any
remaining signing configuration. It never changes the working repository:

```sh
python3 "$HOME_RECIPE/scripts/appshare-home-package-input.py" android "${BUILD_NUMBER:?}" --generated-checkout "$ROOT"
```

```sh
(
  cd apps/mobile/android &&
  ./gradlew :app:assembleRelease --no-daemon --no-configuration-cache \
    -PreactNativeArchitectures=arm64-v8a -PappshareNetworkLibs=required \
    '-Pandroid.packagingOptions.doNotStrip=**/libappshare_net.so'
)
```

The Go build already strips the Network library. A second strip by the Android plugin can rewrite its section table. Compare the SHA-256 of the APK entry `lib/arm64-v8a/libappshare_net.so` with the matching input, and verify the APK contains only the intended ABI.

Inspect the unsigned APK under `apps/mobile/android/app/build/outputs/apk/release/`. Check the manifest for the reserved version and `dev.appshare.android.debug`. The suffix is intentional for the Home Release profile. Verify the generated provider check ran, the APK includes the arm64 Network and Ghostty libraries and the bundled Network notice matches the input. If staging fails, check both ABI hashes, static JNI and asset directories for stale copies, and concurrent Gradle builds in this checkout.

## Verification

Run the focused JavaScript tests in a fresh shell from the mobile repository root.

```sh
(
  set -e
  cd apps/mobile
  for platform in ios android
  do
    T3_MOBILE_TEST_PLATFORM="$platform" vp test run \
      src/features/connection/PairEnvironmentSheet.test.tsx \
      src/features/mirror/useMirrorSession.test.tsx \
      src/features/mirror/MirrorDisplayPopover.test.tsx \
      src/features/settings/appshare-network/appshareNetworkManagement.test.ts
  done
)
```

[Metro](../../apps/mobile/metro.config.js) generates the mobile license index from the installed dependencies and the repository license configuration. Check that the release bundle includes the generated index and that the licenses screen opens. Preserve the Sill, ZXing, Ghostty and font notices alongside their sources. The Go notices are separate platform resources.

A successful unsigned build leaves device acceptance open. Pair once over Wi-Fi. On each supported platform, open a display, choose a window, use the keyboard, and open Terminal. Check that these actions require no further AppShare approvals. Repeat away from Wi-Fi with AppShare Network running under the same account. Check Stop, Sign Out and device removal separately. Stop should preserve the account, and signing out of the network should preserve saved Macs.
