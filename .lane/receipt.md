# Receipt: Mirror Display button state under the opening guard

## Scope

Owned: the Display button's enabled/announced state when the real opening guard
refuses because a Mac-window share is pending (`waitingForWindow`) or the pane
cannot hold the card (`!panelReachable`), on both platforms (iOS/Apple and
Android/Galaxy). Docking was not changed, and no other control's state was touched.

## Baseline and checkout

- Live baseline: `~/orca/workspaces/appshare-07-push` working tree, read-only
  (commit `1e3305cd` plus 72 modified/untracked files; replicated byte-for-byte
  into this checkout). Baseline replica commit: `5b5d3741`.
- Work done only in this checkout:
  `/Users/AleksandrSlobodanyuk/.t3/worktrees/appshare-t3-fork-1210/t3-c1854a31-c96812fc22bc0cf8`
  on branch `t3/mirror-display-guard-state`.
- Change commit (local, not pushed): `aa4b7599`.

## What changed

`MirrorStage.tsx` had two different answers for one condition: `openPopover`
refused on `waitingForWindow` and `!panelReachable`, while the Display button was
disabled only by `session.acting || session.disconnecting`. The button therefore
read enabled (and was announced enabled) while a press could not open anything.

- `mirrorGuards.ts`: added `isDisplayOpeningBlocked(waitingForWindow, panelReachable)`
  as the one predicate.
- `MirrorStage.tsx`: the opening guard, the Display button's `displayDisabled`
  (consumed by both `MirrorTopBar` and `MirrorDuoRail`, so both platforms and both
  labeled/icon-only variants), and the inactive panel's `onOpenDisplay` all use it.
- Tests: a stage regression test for the unreachable pane, and unit vectors for
  both refusal branches plus the admitted case.

## Files and SHA-256 hashes

Live reference (before) -> patched checkout (after):

| File | Before | After |
| --- | --- | --- |
| `apps/mobile/src/features/mirror/MirrorStage.tsx` | `68500040a4a2ce615fd2c097ba1a7262e96bee53b215b24901d46708d6433b23` | `3b1302cce04821fd33d6e864817ea007ce2e6d347dce7fcf788e1af5c50e3fa6` |
| `apps/mobile/src/features/mirror/mirrorGuards.ts` | `db53abdd45ba2e69d8fe3c07b9ebe609d77b7d4a95d2cf9e5083b468ec3a1fd4` | `6660089a6918d89588b964c289bd4aa55cc8f71ea8f10dfac81800e6faf48599` |
| `apps/mobile/src/features/mirror/mirrorActions.test.ts` | `6b8b8975142de226af621c5774f07eb2b8febf7a832d2efea1b107f2baee3c7a` | `5371118e1b7a1498abcc58d36d4382e027d1f19be7ce6ea8fbeb48c50c757ea9` |
| `apps/mobile/src/features/mirror/MirrorDisplayPopover.test.tsx` | `1c38b3ec6042cd6171c8c63891259674642852d8cc58294078fa663336496839` | `c0592aef41dcfad9a07323783280cebb60cec085e715d29a624de0655e6485d2` |

Deliverable patch: `.lane/mirror-display-guard-state.patch`,
SHA-256 `18db241bd9a5798bb013da461a52b9305ed3c837e0e721cb2a63879cc930976e`.
`git apply --check` against the live working tree passes (read-only check; the
live tree was not modified).

## Tests

All commands run from `apps/mobile` in this checkout with
`../../node_modules/.bin/vp`.

1. Red before the fix (baseline `MirrorStage.tsx`, new test only):
   `vp test run --project unit --project react src/features/mirror/MirrorDisplayPopover.test.tsx -t "announces Display disabled when the pane has no room"`
   - iOS: 1 failed, `AssertionError: expected false to be true`.
   - Android (`T3_MOBILE_TEST_PLATFORM=android`): same failure.
2. Green after the fix:
   `vp test run --project unit --project react src/features/mirror/mirrorActions.test.ts src/features/mirror/MirrorDisplayPopover.test.tsx`
   - iOS (Apple): 2 files passed, 132 passed, 1 skipped.
   - Android (`T3_MOBILE_TEST_PLATFORM=android`, Galaxy): 2 files passed, 130 passed, 3 skipped.
3. Adjacent stage coverage:
   `vp test run --project unit --project react src/features/mirror/MirrorRouteScreen.pin.test.tsx src/features/mirror/MirrorStagePermissions.test.tsx`
   - 2 files passed, 9 passed.
4. Typecheck: `vp run typecheck` (apps/mobile). One pre-existing error, unrelated
   to the change: `src/components/ui/SliderRow.android.tsx(63,17) error TS2353:
   'stateDescription' does not exist in type 'SemanticsConfig'`. It comes from the
   reused `@expo/ui` install (different patch hash between the main checkout's
   commit and the live baseline). No errors in the changed files.
5. Lint: not run. `vp lint` cannot load `oxlint-plugin-t3code` because the shared
   node_modules cannot resolve `effect` from that plugin directory, and no install
   is permitted.

## Environment notes (standing disk rules)

- `node_modules` was shared read-only from the main checkout via symlinks
  (33 directories). No per-worktree install, and the shared targets were not
  modified. One compatibility exception: the main checkout is at `c4af2a57`, so
  its `@expo/ui` patch differs from the live baseline's `1e3305cd` lockfile
  (item 4 above; tests unaffected).
- No devices, services, simulators, Gradle or Xcode builds were used, so no
  DerivedData or Gradle cache was touched.

## Closeout status

- Kept: this worktree and branch. The change is committed locally (`aa4b7599`)
  but not pushed (push is out of scope), so the worktree is not eligible for
  removal under the standing rule; closeout is handed to the coordinator.
- `.lane/` holds the patch, this receipt, the baseline file list and a saved copy
  of the fixed stage. Nothing was deleted; no scratch outside the lane folder.
