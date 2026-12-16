# Receipt: extend the Mirror menu order fixture

## Assignment

- Task: extend the existing Mirror menu order fixture with the conditional
  Window, Request control, Gather, Resolution, audio and Reset rows in valid
  combinations; keep iOS and Android order common; pin no duplicate Display,
  input or frame rate where a dedicated control exists. Test-only patch,
  identify any true product failure.
- Assigned checkout: `/Users/AleksandrSlobodanyuk/.t3/worktrees/appshare-t3-fork-1210/t3-2104cf42-59de5a1ca5e01121`
  (branch `t3/mirror-menu-order-fixture`, HEAD `c4af2a57439a01ecac0d6b7010b00e18b33aef21`).
- Baseline (read-only): `/Users/AleksandrSlobodanyuk/orca/workspaces/appshare-07-push`
  (HEAD `1e3305cde5d007dec6254b16a4d6ceafd07fd5e9`, 72 live working-tree changes).
  The live tree is content-identical to snapshot commit
  `f7f68ed463005b68d313ecb31a4541b5278cf8ea`
  (`chore(seed): snapshot appshare-07-push working tree as read-only compare base`,
  parent `c4af2a57`); the snapshot was used inside the assigned checkout so the
  fixture runs against the live baseline without touching it.

## Change (test-only)

One file, the existing pin
`apps/mobile/src/features/mirror/neonRail.pin.test.tsx`:

- `menuProps` is factored into reusable `scalingRow` / `qualityRow` values and an
  `audioRow(sound, mic)` helper; `everyRow` supplies all conditional props.
- Section 2 is now a scenario table run against both `MirrorOverflowMenu`
  (Android grammar) and `MirrorOverflowMenu.ios`: base, every conditional row,
  a Duo window share (rail owns Display and Input), audio pending/unavailable,
  and no optional rows. Each scenario pins the exact order, current values,
  inline picks, and that no row repeats.
- `expectDeduped` pins that Display is never repeated in More (the rail owns
  it), and that Input and Frame rate are each at most one control.
- The Quality page is pinned separately: a root Resolution row suppresses the
  page's Resolution field section; a root Frame rate row must suppress the
  page's Frame rate field section, and the page's field is allowed when no root
  Frame rate row exists.

No product code, native code, configuration or dependency was changed.

## Deliverables

| Item | Path | SHA-256 |
| --- | --- | --- |
| Fixture | `apps/mobile/src/features/mirror/neonRail.pin.test.tsx` | `3026e5ea7c2332c9f7be4d0e6cb76caac6b38da0f45beb3902ec61bc4e5c72dd` |
| Patch | `.lane/mirror-menu-order-fixture/mirror-menu-order-fixture.patch` | `e576de025aabadc296d6ae2dea36d540778e985a4be05bbdb4ce328c434e177b` |
| Final test log | `.lane/mirror-menu-order-fixture/test-run-final.log` | `d38a9bd30702f4448dac3727c4a29a148eb80018e7b8794a855225a5011a229e` |
| Red run (product failure) | `.lane/mirror-menu-order-fixture/test-run.log` | `b7afeafece30c4edb6a39edac91c0f05716314bc24307d2a321221c216a6bbab` |
| Green run with expected-failure marker | `.lane/mirror-menu-order-fixture/test-run-green.log` | `58b467edabea391d6278f8612e110108787f9fc59215964f286b6aa91930de8b` |
| Typecheck log | `.lane/mirror-menu-order-fixture/typecheck.log` | `622482950dc80e36be6c3047cc36aa34d0017b4dca36b11cd3c4636815f8782f` |

Baseline fixture blob: `a2e16d42b7b7e75442289338b03b72d0ce9201fc`.
Patched fixture blob: `b43e07b24fe0e9f0507badfbc337aa7546a9ee66`
(the patch header matches; `git apply --check` against the baseline passes).

## Verification

- `vp test run` over `neonRail.pin.test.tsx`, `MirrorOverflowMenu.test.tsx`,
  `MirrorOverflowMenu.ios.test.tsx`, `MirrorQualitySection.test.tsx`:
  **4 files passed, 30 tests passed, 1 expected fail** (final log above).
- `vp fmt --check` on the fixture: clean.
- `effect-tsgo tsrs --noEmit` in `apps/mobile`: no diagnostic in the fixture.
  The log keeps two pre-existing errors unrelated to this change:
  `SliderRow.android.tsx` (`stateDescription` from the older shared `@expo/ui`
  patch) and the snapshot-only ignored `mirrorCapsuleModel.ts`
  (`CAPSULE_FIT_CHIP`), which is absent from the live baseline tree.
- `vp lint` on the fixture reports only rules already failing on the baseline
  file (long header, section dividers, per-file environment pragma); the new
  prose was cut to satisfy `no-low-value-comments`.

## True product failure identified

In a window share, `MirrorOverflowMenu` keeps the Quality page's Frame rate
field section while the root Frame rate row is already present (disabled with
"Screen shares only."). The page then shows two "Frame rate" controls.

- Cause: `apps/mobile/src/features/mirror/MirrorOverflowMenu.tsx`
  passes `fields={!props.resolution && props.quality?.fields}`. The gate is
  keyed only on the Resolution row, which exists for a screen share but not for
  a window share; `props.frameRate` is present in both.
- Effect: `MirrorQualitySection` renders its `maxFPS` field rows (header
  "Frame rate") next to the root Frame rate choice. The `captureScale` field
  rows are not duplicated because no root Resolution row exists in that state.
- Nuance: the root row caps this phone's stream, while the field changes the
  Mac's max FPS for every device; the root row is disabled during a window
  share, so the field is the only usable one. They still share one visible
  label and one menu, which is what the requested dedupe rule forbids.
- Evidence: the red run above fails
  `the Quality page does not repeat Frame rate while the root row exists`
  with the received text containing `Frame rateAuto. The Mac's now: 60 fps...`.
  The pin is currently marked `{ fails: true }` so the suite stays green until
  the product suppresses the repeated field; once fixed, that test fails and is
  removed. A possible fix (not made here, test-only lane) is to gate the
  `maxFPS` field on `props.frameRate` separately from `captureScale`.

## Environment and closeout

- Dependencies were shared, not installed: root `node_modules`,
  `apps/mobile/node_modules` and each `packages/*/node_modules` are mirrored
  from the main checkout
  `/Users/AleksandrSlobodanyuk/orca/workspaces/appshare-t3-fork-1210` as
  per-entry symlinks (disk rule 2), with local writable `.vite`,
  `.vitest-cache` and `.vite-temp` shadows so the shared caches are not
  written. Shared targets were not modified or deleted. The local root
  `node_modules/effect` link only satisfies the oxlint plugin load.
- No installs, deletions, shared edits, pushes, delegation, dev servers or
  devices were used.
- Closeout: the lane is **not** merged, parked or dropped, so no worktree
  removal was attempted (disk rule 1). The worktree is intentionally dirty
  (baseline materialization plus the fixture) and unpublished; it is kept for
  review and the coordinator owns closeout. `.lane/mirror-menu-order-fixture/`
  is preserved because the receipt cites it; no disposable files were deleted.
