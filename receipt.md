# Receipt: one Frame rate row during window sharing

## Scope

The More menu drew two "Frame rate" controls while a window was shared: the
device stream choice (disabled with "Screen shares only.") and the Mac's own
frame-rate rows under Quality. The Mac's rows still work in a window share, so
the dead duplicate is dropped and the host rows name their scope.

Owned changes: props/labels of MirrorOverflowMenu and MirrorQualitySection plus
targeted regression tests. Host consent rows, display/window controls and
MirrorStage wiring are untouched.

## Base and reference

- Live reference (read-only, inspected only):
  `~/orca/workspaces/appshare-07-push` at `1e3305cd` plus its working tree.
- Compare base in this checkout: seed commit `f7f68ed4` (a byte-identical
  snapshot of that live working tree; verified for the three inspected files).
- The branch was fast-forwarded from its original base `c4af2a57` to that seed
  so the slice is measured against the live snapshot. Nothing was pushed.
- Checkout: `t3/clarify-host-frame-rate-controls`, assigned worktree only.

## Files

Inspected: `MirrorStage.tsx`, `MirrorOverflowMenu.tsx`, `MirrorQualitySection.tsx`.

Changed (base = HEAD/f7f68ed4, new = working tree, sha256):

| File | Base | New |
| --- | --- | --- |
| `apps/mobile/src/features/mirror/MirrorOverflowMenu.tsx` | `713b6b200b2d8c5faa6473187565fbc978ce1c265ef0e78ab170fb90e6613078` | `d7e569a1a25eb45133a03078c51452f5720b62199ea00b6f136b039b08ee3c3d` |
| `apps/mobile/src/features/mirror/MirrorQualitySection.tsx` | `4597d4f6a378e9bd45c9ee91bd3873deaa34e1facc3bf141bd150c679b1dfc77` | `60d57bf50aaeeed286e0496590e295adc107f0f9162af47697025db17b4ee1b4` |
| `apps/mobile/src/features/mirror/MirrorOverflowMenu.test.tsx` | `d48c9d88473e2e4c3804e82fb23761dbdd7ccf01cdc5b228dcf69af1a5ad6f62` | `d761de7d2707dbe3d3817ebb2d454c24c9f52063366fc7fca0cfd549cbf42d5e` |
| `apps/mobile/src/features/mirror/MirrorQualitySection.test.tsx` | `1fbba410ea3b07ce27adce5005ca6786fc21b6624b9936e58b30f2be876c7fe3` | `67c33d6813a38a1361490775fb94ca0e444c85e224c3057da2468bca20900ff5` |

Patch: `frame-rate-scope.patch` (146 lines, 4 files), sha256
`388d9f93f56b7a64369bfc3bd7a486e62a59e9e938d1cef988167f157642c298`.

## The change

- `MirrorOverflowMenu`: derives whether the Quality page will actually draw
  the Mac's frame-rate rows (`settings.supported`, `fields`, `changeField`,
  no root resolution row). When the device frame rate is disabled and those
  rows exist, the device choice row (and its "Screen shares only." note) is
  not drawn. With no host frame rate the disabled row and its reason stay.
- `MirrorQualitySection`: the maxFPS header reads "Frame rate on the Mac"
  (Resolution is unchanged), and the sentence subject is kept separate so no
  translated title is lowercased into another sentence. Row labels, subtitles
  and hints keep their existing text.

## Tests

- Targeted: `vp test run` on `MirrorQualitySection.test.tsx`,
  `MirrorOverflowMenu.test.tsx`, `MirrorOverflowMenu.ios.test.tsx`,
  `neonRail.pin.test.tsx` -> 4 files, 30 passed.
- Regression proof: both new assertions fail on the pre-change source (device
  row still drawn; header still "Frame rate") and pass after it.
- Full mirror directory: 41 files, 543 tests -> 539 passed, 2 skipped, 2 failed.
  Both failures are `mirrorCapsuleModel.test.ts` (NaN width because
  `mirrorCapsuleModel.ts` imports `CAPSULE_FIT_CHIP`, which this snapshot's
  `mirrorSpaces.ts` no longer exports). Pre-existing and unrelated: that test
  imports neither changed component.
- Typecheck (`effect-tsgo tsrs --noEmit`): no errors in changed files.
  Pre-existing errors remain in the snapshot (`SliderRow.android.tsx`,
  `mirrorCapsuleModel.ts`) plus effect brand suggestions.
- Lint: no new violations. Both owned source files keep 22 pre-existing
  `no-untranslated-copy` errors before and after (the file's copy is unwrapped
  throughout; this change adds no new unwrapped string count).
- Format: `vp fmt --check` clean on the four files.

## Limits

- JS-only proof. No simulator, device or native build was run (devices were out
  of scope), so the rendered native menu was not seen.
- `node_modules` (root, `apps/mobile` and package workspaces) was shared from
  the main checkout by symlink per the standing disk rules; nothing was
  installed and the shared targets were not edited. Vite/vitest caches may
  write into the shared `node_modules`.
- i18n debt in `MirrorQualitySection` is pre-existing and untouched beyond the
  owned label; catalogs were not regenerated because no new wrapped string was
  added.
- Nothing was committed, pushed or shared. The live workspace was not modified.
