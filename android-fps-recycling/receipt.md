# Receipt: Android Mirror frame-rate preference across native view recycling

Status: **done, not pushed**. Patch and this receipt live in the assigned checkout only.
The worktree is kept for the coordinator's closeout (no closeout permission here).

## Task

- Locate the revised Android "unset FPS" patch in `~/orca/tmp/appshare-r7-verified/autofps-android`
  or the lane artifacts.
- Against `db83f456` in `~/orca/workspaces/appshare-07-push`, prove omitted / Auto / manual on
  native component recycling with a focused test.
- If no correction exists, supply a minimal fix.

## What was found

- The r7-verified Android deliverable is `auto-fps-android.patch`; its seven apply-check files are
  byte-identical to the same files in `db83f456` (checked with `diff`). So `db83f456` already
  carries the r7 patch.
- No revised variant exists. Bounded `rg`/`fd` over `~/orca/tmp/appshare-r7-verified` found only
  copies with `autoFPS: Boolean = false` and `maxFrameRate = value ?: 0`. The lane branches
  `t3/android-auto-preference-unknown-state` and `t3/android-auto-fps-propagation` are clean at
  `c4af2a57` with no commits. No correction exists, so this lane supplies the fix.

## The defect proven

React Native reuses Android view instances. `onDropViewInstance` returns the view to a pool
(Fabric: `SurfaceMountingManager.kt:1060`; legacy: `ViewManager.onDropViewInstance`), and on reuse
`createViewInstance` calls `updateProperties` with only the new component's props
(`ViewManager.java:190-230`). Expo runs the ViewDefinition's `OnViewDestroys` on drop
(`SimpleViewManagerWrapper.onDropViewInstance` -> `ViewManagerWrapperDelegate.onDestroy`), and its
prop loop only sets keys present in the map.

`maxFrameRate` was a plain `Int` defaulting to 0, and the prop coalesced null to 0:

- omitted (preferences not loaded yet) was indistinguishable from Auto, so an unread preference
  claimed Auto - contradicting `apps/mobile/src/lib/mirrorFrameRate.ts` ("native then sends no Auto
  signal instead of claiming Auto");
- a recycled view kept the previous component's manual cap or Auto claim, because an omitted prop
  never calls the setter.

## The fix (minimal)

- New `MirrorStreamPreferences`: `maxFrameRate: Int?` (null unknown, 0 Auto, >0 cap),
  `autoFPS` true only for explicit Auto, `followsDisplay` true for unknown or Auto,
  `rate()` = cap else display refresh (60 in power save), and `reset()`.
- `AppShareMirrorView`: holds the preferences; `maxFrameRate` is `Int?`; `resetForRecycle()`;
  the display and power listeners resend whenever the rate follows the display.
- `AppShareMirrorModule`: the `maxFrameRate` prop forwards null unchanged; `OnViewDestroys` calls
  `resetForRecycle()`.
- `MirrorTransport`: KDoc only. The wire is unchanged: `autoFPS` is still written only when true,
  so manual and unknown both send no flag.

## Files

- `apps/mobile/modules/appshare-mirror/android/src/main/java/expo/modules/appsharemirror/MirrorStreamPreferences.kt` (new)
- `.../AppShareMirrorView.kt`
- `.../AppShareMirrorModule.kt`
- `.../MirrorTransport.kt` (KDoc)
- `apps/mobile/modules/appshare-mirror/android/src/test/java/expo/modules/appsharemirror/MirrorStreamPreferencesTest.kt` (new)
- Deliverable: `android-fps-recycling/auto-fps-android-recycling.patch`

## Baseline and lane

- Baseline: `db83f456` tree, read from `~/orca/workspaces/appshare-07-push` with `git show`.
  That checkout was not written to.
- Assigned checkout: `~/.t3/worktrees/appshare-t3-fork-1210/t3-c3378182-302187b4e0f7eae4`,
  branch `t3/test-android-fps-recycling`.
- Baseline materialized locally as commit `c9ad1ca4`; the fix is commit `ca3f6295`, unpublished.

## Proof

- Focused classes: `MirrorStreamPreferencesTest` 5, `MirrorViewportTest` 5,
  `MirrorPictureBindingSessionTest` 8, `MirrorSamplePathSourceTest` 8 - 26 tests, 0 failures.
- New cases: `anOmittedPreferenceIsNotAuto`, `autoFollowsTheDisplayAndClaimsIt`,
  `aManualCapIsItsOwnRateAndNeverClaimsAuto`, `aRecycledViewKeepsNothingFromThePreviousComponent`,
  `theModuleKeepsOmittedUnknownAndResetsARecycledView`.
- Full `:appshare-mirror:testDebugUnitTest`: **45 suites, 399 tests, 0 skipped, 0 failures,
  0 errors** (`evidence/gradle-full-suite.log`, `evidence/results-summary.txt`).
- Patch check: `git apply --check` against pristine `db83f456` copies of the edited files
  (`android-fps-recycling/apply-check`).
- Command: `cd apps/mobile/android && JAVA_HOME=<jdk21> ./gradlew --offline :appshare-mirror:testDebugUnitTest`

## Lane notes (seven rules)

1. **Closeout**: handed to the coordinator. The worktree has an unpublished commit and the
   deliverable folder, and this writer has no closeout permission.
2. **Shared dependencies**: `node_modules` and `apps/mobile/node_modules` are symlinks to the main
   checkout `~/orca/workspaces/appshare-t3-fork-1210`; the shared targets were not modified.
   `apps/mobile/android` (generated, ignored) was copied from the `appshare-07-push` working tree.
3. **Builds**: Gradle output stays inside this worktree; nothing was built in `~/orca/tmp`.
4. **Gradle cache**: the shared `~/.gradle` cache, no `GRADLE_USER_HOME` override, no
   `--no-build-cache` (`--offline` only).
5. **Scratch/evidence**: grouped in `android-fps-recycling/` in this checkout.
6. **Other lanes**: no other lane's worktree was touched or removed.
7. **Coordinator report**: not emitted by a writer; rule 7 is the coordinator's shared report.

## Not done by design

No device, no network, no installs, no shared writes, no push and no delegation.
