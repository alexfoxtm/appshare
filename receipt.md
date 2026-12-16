# Receipt: integrated Frame rate scope and menu-order fixture

## Scope

One Frame rate control at a time in the Mirror More menu, from two lanes:

- `frame-rate-scope.patch` (t3-abbe1e73): while a window share disables the
  device Frame rate row, the Mac's working Quality rows are kept and the dead
  device row (with its "Screen shares only." note) is dropped. With no host
  field rows the disabled row and its reason stay.
- `mirror-menu-order-fixture.patch` (t3-2104cf42): the Neon rail pin test now
  walks every conditional root row in valid combinations on both platforms,
  checks no row repeats, and pins the Quality page against repeating a control
  the root already has.

Reconciliation required by "no expected-failure masking": the fixture's
`{ fails: true }` marker is gone. The Quality page's maxFPS field now yields to
the root Frame rate row (the root row owns that control while it is drawn), so
the test passes for real. The Mac's maxFPS field returns whenever the root row
is absent or hidden (a window share), so the working host control is never
lost. The header keeps the existing "Frame rate" label instead of adding
"Frame rate on the Mac": with only one control drawn it is unambiguous, and no
new untranslated copy is introduced.

## Base and reference

- Baseline tree `44809037a40bb850a70a7adedd56c678edb729ba` read read-only
  through `~/orca/workspaces/appshare-07-push` (`git archive <tree>`), exactly
  as assigned. It is a tree object, not a commit.
- Scratch checkout: `.lane/mirror-menu-frame-rate/work`, baseline committed as
  `a154cc4f`. Nothing was written to the shared workspace.
- Source patches (sha256):
  `frame-rate-scope.patch` = `388d9f93f56b7a64369bfc3bd7a486e62a59e9e938d1cef988167f157642c298`;
  `mirror-menu-order-fixture.patch` = `e576de025aabadc296d6ae2dea36d540778e985a4be05bbdb4ce328c434e177b`.
  Both applied with `git apply` to the baseline with no fuzz.

## Files

Changed (base = baseline tree, new = integrated, sha256):

| File | Base | New |
| --- | --- | --- |
| `apps/mobile/src/features/mirror/MirrorOverflowMenu.tsx` | `713b6b200b2d8c5faa6473187565fbc978ce1c265ef0e78ab170fb90e6613078` | `4d1a7deefa0563f489642450c14102d348cfd1a07df131ed394cb3c35e3c057c` |
| `apps/mobile/src/features/mirror/MirrorQualitySection.tsx` | `4597d4f6a378e9bd45c9ee91bd3873deaa34e1facc3bf141bd150c679b1dfc77` | `af304c5af86366e74599dcbf9525d6a33106ee125b80bcf3c736b99ed13be731` |
| `apps/mobile/src/features/mirror/MirrorOverflowMenu.test.tsx` | `d48c9d88473e2e4c3804e82fb23761dbdd7ccf01cdc5b228dcf69af1a5ad6f62` | `3dd930858b831c64999fc63c97201b4c6d603a1e81588a4eb27ff281d8eff79b` |
| `apps/mobile/src/features/mirror/MirrorQualitySection.test.tsx` | `1fbba410ea3b07ce27adce5005ca6786fc21b6624b9936e58b30f2be876c7fe3` | `4456ebdc97c3b304ed05e804189f8a21b195a900efa65594a273efef97ac1414` |
| `apps/mobile/src/features/mirror/neonRail.pin.test.tsx` | `0281006f64f34e2b24f29a062671df83e41dcd1ddce1f541f7771f9305e172d6` | `7d17d0899a72aa1009f8b56d61bcf8c9ca523e300ee08759d8d7ce677190c3d2` |

Deliverable patch: `frame-rate-scope-integrated.patch` (5 files, 291
insertions, 36 deletions), sha256
`6aebfc9c16fb050223012220ebf63d53c5ff43f7648c2b205207746e55042cc2`.

## The change

- `MirrorOverflowMenu`: from the first patch, `hostFrameRateShown` (Quality
  section supported, no root Resolution row, host field rows and a field
  changer) and the derived `frameRate`; the device choice row is dropped only
  when it is disabled and the Mac's rows will draw. Added the one
  reconciliation line `frameRateField={frameRate === null}` for the Quality
  page.
- `MirrorQualitySection`: new optional `frameRateField` prop (default drawn).
  The maxFPS field section yields when it is `false`; the capture-scale
  (Resolution) section is unaffected. Header stays "Frame rate".
- Tests: both patches' additions are kept. The header assertions in
  `MirrorQualitySection.test.tsx` and `MirrorOverflowMenu.test.tsx` name the
  reused "Frame rate" label. The pin test's expected-failure marker and its
  comment are removed; the test now passes.

## Tests

- Targeted, integrated: `vp test run` on `MirrorQualitySection.test.tsx`,
  `MirrorOverflowMenu.test.tsx`, `MirrorOverflowMenu.ios.test.tsx`,
  `neonRail.pin.test.tsx` -> 4 files, 32 passed, 0 expected fail
  (`test-run-integrated-final.log`; both platforms: the pin test loops the
  Android and iOS variants, and `MirrorOverflowMenu.ios.tsx` re-exports the
  same component).
- A/B proof: with only the two source patches, the same command gives 31
  passed | 1 expected fail (`test-run-patches-only.log`); with the
  reconciliation, 32 passed (`test-run-integrated.log`). The converted pin test
  passes by name, not skipped (`test-run-pin-verbose.log`).
- Fallback proof: the first patch's test still shows the disabled device row
  and "Screen shares only." when the Mac has no field rows.
- Full mirror directory: 41 files, 547 tests -> 543 passed, 2 skipped, 2 failed
  (`test-run-mirror-dir.log`). Both failures are `mirrorCapsuleModel.test.ts`
  (NaN width): `mirrorCapsuleModel.ts` imports `CAPSULE_FIT_CHIP`, which this
  snapshot's `mirrorSpaces.ts` does not export. Pre-existing and unrelated;
  that module imports neither changed component.
- Typecheck (`effect-tsgo tsrs --noEmit`): 2 errors, both pre-existing
  (`SliderRow.android.tsx`, `mirrorCapsuleModel.ts`); none in the changed files
  (`typecheck.log`).
- Lint on the 5 files: identical before and after - 22 pre-existing
  `no-untranslated-copy` in `MirrorQualitySection.tsx` and 1 pre-existing
  `no-dom-test-environment` in `MirrorOverflowMenu.test.tsx`
  (`lint-baseline.log`, `lint-integrated.log`).
- Format: `vp fmt --check` clean on all 5 files.

## Limits

- JS-only proof (Vitest + jsdom). No simulator, device or native build was run,
  so the rendered native menu was not seen. No devices were touched.
- `node_modules` (root, `apps/mobile`, workspace packages) was shared from the
  main checkout by symlink per the standing disk rules; nothing was installed
  and the shared targets were not edited. Vite/vitest caches may write into the
  shared `node_modules`. One local `oxlint-plugin-t3code/node_modules/effect`
  symlink to the main checkout's store lets the lint plugin load; it lives in
  the lane scratch only.
- No network, no pushes, no delegation, no shared-checkout edits. The lane
  worktree was not committed to; the integrated result lives in
  `.lane/mirror-menu-frame-rate/work` and as the delivered patch.
- Catalog regeneration was not run: no new wrapped string was added
  ("Frame rate" is reused).
