# Receipt: only-display accessibility consequences

## Task

In `MirrorDisplayPopover`, make the **Use only this display** and **Restore Mac
windows** rows speak the existing localized consequences before activation,
without a second selected announcement and without behavior changes. Scope
owned: these accessibility props plus one focused test.

## Baseline

- Source of truth: read-only current working files of
  `/Users/AleksandrSlobodanyuk/orca/workspaces/appshare-07-push` (HEAD
  `1e3305cd`, branch `t3/push-07`). Nothing in that workspace was edited.
- My checkout: `t3-2e5f8621-…` worktree, branch
  `t3/mirror-display-accessibility`, kept at base `c4af2a57` with the current
  working files synced into the worktree for verification.
- Note: the seed snapshot commit `f7f68ed4` is slightly older than the current
  working files (32 paths differ, mostly files since removed from the shared
  tree). I verified the two owned files against the live working files, not
  the snapshot: `MirrorDisplayPopover.tsx` matched, and
  `MirrorDisplayPopover.test.tsx` was re-copied after it diverged.

## Change (minimal)

`apps/mobile/src/features/mirror/MirrorDisplayPopover.tsx`:

- Hoisted the existing localized consequence into one
  `onlyDisplayConsequence` string (same `gt` messages as before).
- The row keeps `detail={onlyDisplayConsequence}` for the visible caption and
  now also passes `hint={onlyDisplayConsequence}` to the existing `PickerRow`
  hint prop (`accessibilityHint`).

Why a hint: the string describes the result of the action, which is exactly
what `accessibilityHint` is for, and it is the house pattern here
(`ListChoiceRow`, `ListToggleRow` pass their description as the hint). The
accessible name stays the action text, `accessibilityValue` stays unset and no
`selected` state is added, so nothing is announced twice. No press handler,
disabled state, layout or copy changed.

`apps/mobile/src/features/mirror/MirrorDisplayPopover.test.tsx`:

- One focused test, "speaks the only-display consequences before activation
  without a second state": for both row states it asserts the hint equals the
  visible consequence, the label is exactly the action, and `aria-selected` /
  `aria-valuetext` are absent.

## Verification

Environment: dependencies reused (no install) from worktree
`t3-f42ea189-3144c21ed05b91f2`, which is at the same `1e3305cd` commit.

| Check | Command | Result |
| --- | --- | --- |
| Focused test, iOS | `T3_MOBILE_TEST_PLATFORM=ios vp test run src/features/mirror/MirrorDisplayPopover.test.tsx -t "speaks the only-display consequences…"` | 1 passed |
| Focused test without the fix (red proof) | same, `hint` removed | 1 failed: `expected null to be 'Move Mac windows here until you disco…'` |
| Whole file, iOS | `T3_MOBILE_TEST_PLATFORM=ios vp test run src/features/mirror/MirrorDisplayPopover.test.tsx` | 121 passed, 1 skipped |
| Whole file, Android | `T3_MOBILE_TEST_PLATFORM=android vp test run src/features/mirror/MirrorDisplayPopover.test.tsx` | 119 passed, 3 skipped |
| Typecheck | `effect-tsgo tsrs --noEmit` in `apps/mobile` | No findings in the two owned files. One pre-existing error from `mirrorCapsuleModel.ts`, a stale base-checkout file that is no longer in the current shared tree and could not be deleted under the no-deletion rule. |
| Lint | `vp lint <two files>` | Not verified: oxlint's JS plugin cannot resolve `effect` from the shared pnpm layout. |

Evidence paths (inside this checkout):

- `.subagent-evidence/mirror-display-a11y.patch`
- `.subagent-evidence/mirror-display-a11y.hashes.txt`
- `.subagent-evidence/test-ios.log`
- `.subagent-evidence/test-android.log`
- `.subagent-evidence/test-red-without-fix.log`
- `.subagent-evidence/typecheck-mobile.log`
- `.subagent-evidence/lint.log`
- `.subagent-evidence/apply-check/` (patch applied to a fresh copy of the
  current shared files; reproduced the result hashes exactly)

## Hashes (SHA-256)

Baseline (shared working files):

- `MirrorDisplayPopover.tsx` `0850c83e3857b165825fe73d83f2c0bda3a80d02fb6c7bb3497910b8c9b02924`
- `MirrorDisplayPopover.test.tsx` `1c38b3ec6042cd6171c8c63891259674642852d8cc58294078fa663336496839`

Result (this checkout):

- `MirrorDisplayPopover.tsx` `20556e53ba99ed6b322c09b892763e5e0bb5e6d74f352c4d993123a6840b85b5`
- `MirrorDisplayPopover.test.tsx` `d84ecfb462505643530c57e8fd46d5316b3c1c32c92a2fb1257169ceb823ae5b`

Patch `c0c33c10bddfe0c7875b920de8837f94145d7ac43b6329cce611206778adae7f`

## Disk rules and closeout

- Node modules were reused, not installed: hardlink copy (`cp -al`) from
  `t3-f42ea189-3144c21ed05b91f2`. This is recorded as an exception to the
  symlink wording: it avoids a per-worktree install while keeping new caches
  local. Vitest cache entries are shared inodes, so running tests rewrote
  cache contents in the donor's `node_modules/.vitest-cache`; no source or
  package files of the donor were changed (checked by mtime).
- No shared edits, no deletion, no installs, no devices, no services, no push,
  no delegation. Nothing was removed from the shared workspace.
- Closeout: **not performed, handed to the coordinator.** This worktree is
  dirty by design (current shared files synced in plus the two-file change) and
  nothing is pushed. Keep the worktree and branch for review; a writer without
  closeout permission does not remove it.
