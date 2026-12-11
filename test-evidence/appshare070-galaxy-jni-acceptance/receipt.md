# AppShare 0.7 Galaxy JNI/product acceptance, round 1 of 3

Written 2026-12-11 by the test sub-agent. Read-and-verify pass plus an offline
module compile/package in disposable scratch. No device, no install, no APK
launch, no emulator, no live JNI loader, no external write, no sign, no push,
no upstream merge, no new worktree, no integration change.

Evidence labels: **[SRC]** read in source at the named commit, **[ART]** read
from an actual artifact or toolchain file, **[RUN]** produced by a command in
this pass, **[REC]** stated in an existing receipt, **[UNVERIFIED]** not checked.

## Verdict

| Question | Result |
| --- | --- |
| B1 module compiles and packages on Android | **PASS** - AAR built, both ABIs and notices inside [RUN] |
| Engine ABI hashes match the P0 manifest | **PASS** - source and merged inputs byte-identical [RUN] |
| JNI entry names match the Go exports | **PASS statically** - both ABIs, both symbols [RUN] |
| Expo registration enabled in the app | **NO** - Expo config is Apple-only; native entrypoint stays disabled [SRC] |
| On-device load-only JNI smoke | **NOT EXECUTED** - no device may be used and the live loader must not run |
| Four Galaxy acceptance points physically accepted | **NOT CLAIMED** - source mapping only; two points are missing functionality |

## Pins and provenance

| Item | Value |
| --- | --- |
| Owned worktree (sole) | `/Users/AleksandrSlobodanyuk/orca/workspaces/appshare-fork-lanes-1210/docs-t3-json` |
| Owned branch | `t3/fork-docs-t3-json-1210` |
| Owned HEAD (preserved) | `81996a6987b00eee67a854f0735ecdc398a418b0` |
| Owned status | clean, 0 dirty paths before and after this pass |
| Top-level | the worktree root itself (verified with `git -C ... rev-parse --show-toplevel`) |
| Common git dir | `/Users/AleksandrSlobodanyuk/orca/workspaces/appshare-t3-fork-1210/.git/worktrees/docs-t3-json` |
| Lane base | `84b4c53dd897d031aef503e021cea87ec92c2b50` |
| B1 R3 merge (dormant) | `5f3c7c259fcccda1fab009abce9a7f3bb04865f5` |
| Its parents | `84b4c53` + `36dc1d7a7d85343f2275303e5fac33fae4837a17` (frozen B1 R3) |
| Source used for this pass | exact extract of `5f3c7c25` |

`5f3c7c25` is exactly "lane base `84b4c53` plus the R3 B1 delta `36dc1d7a`"
(parents verified with `git rev-list --parents -n1`) [RUN]. No existing
disposable tree was pinned there, so this pass created its own; nothing
already built was duplicated or discarded.

Every git command used the explicit form `git -C <absolute path> ...`; the
exact commands and outputs are in `logs/00-pins.txt`. The source extract is a
`git -C <owned> archive 5f3c7c25 | tar -x -C <lane>/tree`, and a spot hash of
`PairingCoordinator.kt` equals its git blob (`ecf4af70…`) [RUN].

The integration branch tip moved during the pass (`bc13ab55` -> `7f1b6da8`).
The four acceptance areas are byte-identical between `5f3c7c25` and
`7f1b6da8` (`git -C ... diff --stat 5f3c7c25 7f1b6da8 -- apps/mobile/src/features/{settings,mirror,connection} apps/mobile/src/Stack.tsx ...` is empty) [RUN].

## Scratch and slot

- Lane: `/Users/AleksandrSlobodanyuk/orca/tmp/appshare-mobile-070/galaxy-jni-acceptance`,
  created with plain `mkdir` (parent existed, no `-p`).
- Shared compile slot: top-level `mkdir ~/orca/tmp/twindesk-compile-slot`,
  acquired with 0 s wait, released with `rmdir` after the build [RUN].

## Toolchain

| Item | Value | Source |
| --- | --- | --- |
| JDK | OpenJDK 17.0.21.1 (Homebrew), `JAVA_HOME` set | [ART] |
| Gradle | wrapper `gradle-9.4.1-bin` | [ART] |
| Android compile SDK | 37 (saved 319 APK `platformBuildVersionCode='37'`) | [ART] |
| App min / target SDK | 24 / 36 | [ART] |
| Kotlin (JVM harness) | 2.2.21, toolchain 17 | [ART] |
| NDK recorded in the engine slices | `r29`, API 30 in `.note.android.ident` | [ART] |
| Saved project NDK / CMake pin | 27.1.12297006 / 3.30.5 | [REC] `galaxy-build/r3/receipt.md` |

The module's `build.gradle` declares Java 21 for its unit-test launcher; those
Android unit tests were not run (JVM-only harness below), so that toolchain was
never needed.

## B1 module at the exact pin

`apps/mobile/modules/appshare-network/android/**` at `5f3c7c25` is identical
to the frozen `36dc1d7a` (the R3 merge only added iOS files, the module README
and the shared config) [SRC]. It contains the Kotlin bridge, the ported
`sill.protocol`/`sill.android.embedded` sources, 10 JVM test classes, and the
Apache-2.0 `third_party/sill` license inputs.

## Offline JVM suite [RUN]

`./gradlew test --offline --no-daemon` in `jvm-check` (own project cache and
outputs, exact-pin sources read in place): **75 passed, 0 failed**.
Log: `logs/10-jvm-tests.log`.

| Class | Tests |
| --- | --- |
| AndroidSupport | 3 |
| DeviceIdentityPolicy | 3 |
| LanDiscoverySeam | 17 |
| NetworkCallPolicy | 3 |
| NetworkPairInvite | 3 |
| NetworkPairing | 9 |
| PairedMacs | 10 |
| PairingCoordinator | 12 |
| PairingVectors | 4 |
| SessionDialer | 6 |
| StrictJson | 2 |
| NativeRegistration (this pass) | 3 |

`NativeRegistrationTest` (this pass) is a typed offline load-only check: it
reflects on `NativeNode`, asserts the public static native
`String call(String)` surface, and asserts there is no static initializer, so
class resolution cannot run a library loader. It **never calls `load()`**.

## Android module compile and packaging [RUN]

`./gradlew :appshare-network:compileDebugKotlin
:appshare-network:mergeDebugJniLibFolders :appshare-network:mergeDebugAssets
:appshare-network:bundleDebugAar --no-daemon` in a disposable generated
project, with the module included as a plain Gradle library
(`include ':appshare-network'` -> the exact-pin module dir). **No Expo
registration was added**, so no native entrypoint was enabled.
Log: `logs/21-android-module-online.log`, **BUILD SUCCESSFUL in 27 s**
(91 tasks, 55 executed).

- AAR: `tree/apps/mobile/modules/appshare-network/android/build/outputs/aar/appshare-network-debug.aar`,
  15,313,878 bytes, SHA-256 `fd8c2b14127b79d5b6cbced3bc67ed06bfa1c3559a046e59d95e7db889105bca`.
- AAR manifest: package `expo.modules.appsharenetwork`, `minSdkVersion 24`,
  `INTERNET` + `ACCESS_NETWORK_STATE` [ART].
- AAR entries: `assets/NetworkNotices.txt`, `jni/arm64-v8a/libappshare_net.so`,
  `jni/x86_64/libappshare_net.so`; `classes.jar` contains
  `AppShareNetworkModule` and the `sill.android.embedded` classes [ART].

An earlier offline attempt failed only because two AndroidX artifacts
(`androidx.lifecycle:lifecycle-process:2.8.3`,
`lifecycle-viewmodel-ktx:2.8.3`) were not in the shared Gradle cache
(`logs/20-android-module.log`). Root dependency: offline cache gap, not source
or packaging. The online resolution in `logs/21` succeeded; the toolchain and
dependency versions are unchanged.

## ABI hashes [RUN]

`network-libs.sha256` (module) against the P0 directory
`~/orca/tmp/appshare-mobile-070/network-libs/android`:

| File | SHA-256 |
| --- | --- |
| `jniLibs/arm64-v8a/libappshare_net.so` | `95d2e3d93475c4cf0a22c6788842af1519c528ef629f3f6e05be9cb749127225` |
| `jniLibs/x86_64/libappshare_net.so` | `95f63e1b21ff8cc5ea014d78f47c85af2b8e037bee663726188a18574b0584d3` |
| `assets/NetworkNotices.txt` | `78f619f629f7d5f3ee69c689f728ed82c8d99d1ae13eb69f366dc7f1e9decb1a` |

All three: OK. `mergeDebugJniLibFolders` and `mergeDebugNativeLibs`
intermediates are byte-identical to these inputs [RUN].

**Packaged caveat:** AGP ran `stripDebugDebugSymbols`, so the `.so` bytes
inside the final AAR differ from the P0 inputs: arm64 `3a0f0e13…e432ea`,
x86_64 `389744a5…67d44d`. The `NetworkNotices.txt` asset is unchanged
(`78f619f6…`). The `verifyAppShareNetworkLibs` gate covers the staged and
merged inputs, not the post-strip AAR bytes. JNI exports and
`.note.android.ident` survive the strip [RUN].

## ELF and JNI registration [RUN]

Log: `logs/01-p0-elf-jni.txt`.

| Property | arm64-v8a | x86_64 |
| --- | --- | --- |
| ELF | 64-bit, AArch64 | 64-bit, x86-64 |
| `DT_NEEDED` | liblog, libdl, libc | same |
| Exported JNI | `Java_sill_android_embedded_NativeNode_call`, `Java_sill_android_embedded_NativeInterfaces_publish` | same |
| `JNI_OnLoad` | absent | absent |
| `.note.android.ident` | API 30, `r29` | API 30, `r29` |

Registration is name-based, not `RegisterNatives`: the Go engine exports the
`Java_…` symbols and the Java/Kotlin declarations
(`NativeNode.call(String): String`, `NativeInterfaces.publish(String): Boolean`)
carry the same package and names. `consumer-rules.pro` keeps both classes and
all native methods. This is a static match, not a runtime load.

**Unexecuted smoke, labeled honestly:** an on-device instrumentation test that
only calls `NativeNode.load()` and checks the method is registered was **not
written into a build and not run**. It needs a device/emulator (forbidden here)
and would execute the live loader (forbidden here). The typed offline
reflection test above is the substitute; the runtime loader remains unproven.

## Expo registration [SRC]

- `apps/mobile/modules/appshare-network/expo-module.config.json` at `5f3c7c25`
  is `{"platforms": ["apple"], ...}` - **Apple only**.
- The module has no `package.json` and no JS `src/index` at this pin, so there
  is no JS entrypoint either.
- The combined Android entry
  (`"platforms": ["apple","android"]`, `"android": {"modules":
  ["expo.modules.appsharenetwork.AppShareNetworkModule"]}`) is documented in
  the module README as a handoff and was **not applied**.
- In this pass the module was included only as an explicit Gradle library to
  compile/package it; the app's Expo autolinking never saw it.

Reference artifact, the saved 319 APK
(`galaxy-build/r3/artifacts/AppShare-0.7.0-319-upgrade-debug.apk`, read-only
`aapt2`, no install) [ART]: package `dev.appshare.android.debug`, versionCode
319, versionName 0.7.0, label `AppShare`, minSdk 24, targetSdk 36, compileSdk
37, native-code `arm64-v8a`, 43 `.so` files - **none** `libappshare_net`, no
`NetworkNotices` asset, and 0 `appsharenetwork` strings in `classes.dex`. The
bridge is dormant in the shipped app.

## Notices and license inputs [RUN]

Log: `logs/02-notices.txt`.

| Input | SHA-256 | Note |
| --- | --- | --- |
| root `LICENSE` | `935d8f2a…614b43` | original MIT (T3 Tools Inc.) |
| module `third_party/sill/LICENSE` | `305198af…10be0` | Apache-2.0 (ported Sill client) |
| module `third_party/sill/NOTICE` | `4034d7d5…37f` | Sill attribution |
| staged `NetworkNotices.txt` | `78f619f6…ecb1a`, 164,830 bytes | full Go/Apache notice input from P0 |

Every one of the 26 Go modules recorded in the `.so` build info appears in
`NetworkNotices.txt` (26/26 OK), including `tailscale.com`, `gvisor.dev/gvisor`
and the Go toolchain BSD/PATENTS text. The AAR carries the notices asset with
the same hash.

**Association gap:** `third-party-licenses.config.json` has 0 `appshare`
entries, so the Go engine notices are packaged as an asset but are **not**
listed in Settings > Open source licenses. The MIT root license and the Apache
Sill inputs are in the source tree, not in the app's generated license
manifest for this module.

## API floor (activation issue, separate from package proof)

- `AndroidSupport.MIN_SDK = 30`; below 30 every Expo function answers
  `unsupported-os` and no runtime/key store is constructed [SRC].
- The engine slices declare **API 30** in `.note.android.ident` (NDK r29) [ART].
- The app and the AAR manifest stay at **minSdk 24** [ART/SRC].

So the module can be installed on API 24-29 but is inert; the native floor and
the code guard agree at 30. Whether the scanner integration enforces 30 before
touching the loader is **not yet proven** - see the activation issues below.

## R3 remaining activation issues (not package proof)

Recorded separately, as handed off by B1 R3 (`network-android/round-3-receipt.md:222-223`)
and the coordinator:

1. **Native API floor.** The native client needs API 30; the app ships
   minSdk 24. The scanner/pairing caller must refuse < 30 before any JNI load.
   Source: `AndroidSupport.kt`, module README "Android API floor".
2. **Concurrent canceled dial release.** A dial canceled while the engine open
   is in flight must not leak the late bridge/socket. The deadline path is
   tested (`aDeadlineDuringTheEngineDialIsATimeoutAndReleasesTheLateBridge`);
   the concurrent-cancel variant is not proven. Source:
   `SessionDialer.kt` pending/cancel paths.
3. **Malformed stored peer ID.** Saved-Mac records are validated for identity
   fields and unreadable stores fail closed, but a stored peer/node ID with
   malformed syntax is only compared as a string, not validated. Source:
   `PairedMacs.kt` (`find`, `conflicts`, `forget`).

None of these is a packaging failure; all three block enabling the Android
entrypoint.

## Four Galaxy acceptance points (source mapping, no physical claim)

"Latest reachable 0.7 source" = `7f1b6da8`; the mapped files are identical at
`5f3c7c25` and `7f1b6da8`. These are **off-device** requirements only. Physical
Galaxy acceptance is **not claimed**.

### 1. Appearance selection

- Exists: `features/settings/SettingsAppearanceRouteScreen.tsx` (theme,
  Android navigation, text, terminal, code, tool-call sections),
  `features/settings/appearance/**`, `lib/appearancePreferences.ts`
  (normalize/resolve), persistence through `state/preferences` +
  `persistence/mobile-preferences.ts`.
- Missing: no appearance-specific test or render receipt; only the route
  reachability is tested (`settingsReachability.test.ts`).
- Minimal off-device fixture: jsdom render of `ThemeAppearanceSection` inside
  `AppearancePreferencesProvider` with a stub preference store; select a
  non-default theme/font size, assert the saved value and a re-render; plus
  pure tests for `normalizeBaseFontSize`/`resolveAppearancePreferences` bounds.

### 2. Sign Out clearance

- **Missing functionality.** At `7f1b6da8` there is no "Sign Out"/"Log out"
  control anywhere under `apps/mobile/src` (`git grep` is empty). The closest
  existing action is **Remove environment** (`ConnectionsRouteScreen.tsx`,
  `useConnectionController.ts` -> `environmentCatalog.remove`), and there is
  only a comment about a sign-out snapshot in `use-composer-drafts.ts:1294`.
- Fixture requirement: none can be written against a nonexistent control. A
  future one must assert that removing/signing out clears environment
  credentials, composer drafts and the B1 no-backup store. Recorded plainly as
  not implemented.

### 3. Settings layout / scoped label

- Exists: `features/settings/components/SettingsScreen.tsx`,
  `SettingsSection.tsx` (sidebar `SettingsSidebarContext.selected`),
  `SettingsRow.tsx` (composed accessibility label, `selected` state),
  `settings-page-targets.ts` (`SettingsAppearance`,
  `SettingsOpenSourceLicenses`).
- Missing: no render test for the sidebar/selected row; only route navigation
  is covered (`settingsReachability.test.ts`).
- Minimal off-device fixture: render the Settings list with the sidebar context
  set to `SettingsAppearance` and assert the Appearance row is the only
  selected one and its label is scoped to that page; assert the target list is
  exhaustive against the stack routes.

### 4. Mirror controls / Spaces / Disconnect

- Exists: `MirrorControlCapsule.tsx` (Display, Fit, Disconnect with a scoped
  `Disconnect from <mac>` label and confirm dialog), `MirrorStage.tsx`,
  `useMirrorSession.ts` (token-fenced stop-then-disconnect), `mirrorGuards.ts`,
  `MirrorDisplayPopover.tsx`, `MirrorRouteScreen.tsx`.
- Missing: **Spaces** is omitted on purpose (`MirrorDisplayPopover.tsx:6-7`,
  `useMirrorSession.ts:18` - the native contract has no Spaces data); no entry
  point navigates to the Mirror route (only the route exists in `Stack.tsx`);
  no render test for the capsule/popover (the existing tests are pure logic and
  hook tests).
- Existing off-device receipt: `fold-consumer/receipt.md` records the mirror
  suite `vitest-mirror.log` - 4 files, 35 tests passed (`mirrorActions`,
  `mirrorLayout`, `useMirrorSession`, `useMirrorPosture`) [REC].
- Minimal fixture: render `MirrorControlCapsule` with a stub `disconnect` and
  assert the confirm path passes the captured token and that a stale token
  reports without a disconnect; render `MirrorDisplayPopover` with an empty
  `Sources` and assert no Spaces section appears.

## Limits

- No APK of my own was assembled; the package proof is the module AAR. The
  `aapt` facts come from the saved 319 APK as a reference, not from this build.
- No device, emulator, install, launch, adb input or live JNI load.
- Autolinking with the combined config is not proven (it was deliberately not
  enabled).
- The AAR `.so` payload is post-strip and does not hash-equal the P0 inputs;
  only the staged/merged inputs do.
- The four-point mapping is source-level; there is no rendered UI evidence.
- Runtime behavior below API 30, AndroidKeyStore continuity and a real Mac
  exchange remain unverified.

## Files

All under `/Users/AleksandrSlobodanyuk/orca/tmp/appshare-mobile-070/galaxy-jni-acceptance`:

- `receipt.md` (this file)
- `logs/00-pins.txt`, `logs/01-p0-elf-jni.txt`, `logs/02-notices.txt`,
  `logs/03-aar-package.txt`, `logs/10-jvm-tests.log`,
  `logs/20-android-module.log` (offline cache miss),
  `logs/21-android-module-online.log` (success)
- `tree/` exact `5f3c7c25` extract; `jvm-check/` and `android-check/` own
  harness copies; `aar-check.vo65/`, `classes-check.*/` extracted AAR payloads;
  `go-deps.txt`
