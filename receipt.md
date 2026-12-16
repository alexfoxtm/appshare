# Receipt: mobile Match request sizing (revision of the held patch)

## Task

Own only the Match sizing and its tests: revise the held
`match-request-sizing.patch` (lane `t3-6884f444`) so that the size a phone asks
for when sharing the Mac's "Match this device" virtual display is the exact
resting picture slot - the floating-toolbar override included - and never the
IME/accessory-reduced pane or an IME-collapsed banner. A fresh Match with no
usable size is refused by the Mac (`StreamCoordinator.startViewerMirror`:
`guard let w = request.w, let h = request.h ...`), so the phone must not send
one. The live input viewport and physical sharing stay untouched.

## Baseline

- Source tree: `3070de3ccb1ce8a43700b7f0a07f780772672a6a` from
  `~/orca/workspaces/appshare-07-push` (HEAD `1e3305cd` plus its 74
  working-tree paths), read with `git show`; nothing was written there.
- The held patch applies to that tree (one held hunk has a stale context line;
  it was rebased by hand and the result is in the deliverable).

## What the revision changes against the held patch

The held patch derived the Match size from the chrome at rest
(`deriveMatchRequestRect(input)`) but ignored what `MirrorStage` does after
that chrome: the floating Duo toolbar overrides the picture slot to the whole
window, and the Android overlay grammar ignores the bar. It also decided the
Android overlay from the *live* banner, and attached `size` to every screen
share.

1. **Exact resting geometry, floating override included.**
   `mirrorChrome.ts` now exports `restingChromeInput` (keyboard and key
   accessory zeroed), `deriveMatchRequestRect(chrome, window, {floating,
   overlay})` and `matchRequestSize(rect)`. `MirrorStage` derives the rest
   chrome once, re-evaluates the Duo floating-toolbar decision on it (the
   decision is now one helper used for both the live rail and the rest slot),
   and asks for the window when the resting toolbar floats or the Android
   overlay grammar applies, else for the resting content.
   - Duo 951x669, 84 pt right band / 34 pt bottom, rail docked (vertical
     hinge): `867x635` - the picture really does give up that column.
   - The same Duo flat (no hinge) with the floating toolbar: `951x669`, the
     window, with and without the IME - not `867x635`.
2. **Resting Android banner, not the IME-collapsed one.** The overlay decision
   reads the rest chrome's banner, and the Match derivation keeps the last
   banner height measured while the IME/accessory was down (falling back to
   the platform default), so a band collapsed by the IME cannot size Match.
3. **No IME/accessory sizing.** `keyboardReservedHeight` 1/248/336/800 and
   `keysOpen` produce the same Match rect; the live `pageRect` still shrinks
   with the IME (asserted in the same tests).
4. **No invalid selection.** `matchRequestSize` returns null for a non-finite
   or non-positive slot. `MirrorStage` refuses a Match selection in that case
   with a local notice and sends nothing; the Mac never sees the request.
5. **Physical sharing untouched.** `size` travels only when the selected
   display is the matching one; the native composer still gates on the
   virtual-display id. Physical/default shares carry no `size` (the held
   patch had added it to every screen share and updated five expectations for
   it; those are back to no size).

Native changes are kept: `matchRequestWH` (iOS) / `matchRequestSize` (Android)
take the size only for the virtual display, only on an initial stream, only
without the control bit; the queued Android resume keeps the size. Kind 9
viewports still use the live pane.

## Deliverable

`match-request-sizing.patch`: 1077 lines, 17 files, 645 insertions,
98 deletions. SHA-256
`22ff24f5862bbe6af0eb4c5e7af886e72b0e8a8ca4312be79b65d444d0766662`.
Applies cleanly to the baseline tree (`git apply --check`).

## Evidence (all offline, in this lane)

The deliverable tree was re-created from the baseline tree, the patch applied,
and every check below run on it (logs in `.lane/logs/`):

- `vp test run .../mirrorChrome.test.ts .../MirrorDisplayPopover.test.tsx`
  (iOS): 2 files, 164 passed, 1 skipped. Android
  (`T3_MOBILE_TEST_PLATFORM=android`): 2 files, 161 passed, 4 skipped.
  - Duo test asserts `{width: 951, height: 669}` with and without a 336 pt IME.
    Against the held derivation it fails with `{867, 635}`.
  - The invalid-selection test (fold at y=0 leaves the picture no height)
    asserts no `shareRoute` call and the local notice.
- Kotlin pure suite (`gradle --offline test --tests
  expo.modules.appsharemirror.MirrorMatchRequestTest`, shared `~/.gradle`
  cache): 6/6 PASSED, BUILD SUCCESSFUL (display gate, absent/unusable sizes,
  rounding and wire bounds, payload vs pane, bridge shape parsing, control
  requests never carry w/h).
- Swift probe `run-probes.sh --probe MirrorMatchRequest`: PASS.
- Whole Mirror JS feature suite on the same content: iOS 546 passed, 2
  skipped, 2 failed; Android 544 passed, 4 skipped, 2 failed. The two failures
  are pre-existing in the baseline (`mirrorCapsuleModel.test.ts` imports
  `CAPSULE_FIT_CHIP`, which the baseline `mirrorSpaces.ts` does not export) and
  are unrelated to Match sizing.
- Typecheck (`effect-tsgo tsrs --noEmit`, apps/mobile): no diagnostics in any
  touched file; the baseline's unrelated errors remain.
- Format: `vp fmt --check` clean on the four touched TS files.

## Not run / limitations

- Lint could not run in the scratch checkout: the oxlint JS plugin cannot
  resolve `effect` from this lane's symlinked modules. No lint finding was
  produced; formatting and typecheck are clean.
- `i18n:check` already fails on the baseline catalogs (with the new `gt`
  notice removed too); no catalogs were regenerated in this lane.
- No device, simulator app, Mac, network, install, push or delegation.

## Disk / closeout status

- Scratch is one lane folder: `.lane/base` (working copy), `.lane/verify`
  (nested git repo at the baseline tree used to generate and re-verify the
  patch), `.lane/logs` (evidence), `.lane/changed-files.txt`. Deliverables at
  the worktree root.
- Shared dependencies were used by symlink only (root, `apps/mobile` and
  `packages/*/node_modules` from `~/orca/workspaces/appshare-t3-fork-1210`);
  the targets were not modified. Gradle used the shared `~/.gradle` cache; no
  per-lane cache or installs.
- **No closeout performed**: this writer has no closeout permission. The
  worktree is intentionally kept (untracked `.lane/`, patch and receipt).
  The coordinator may remove `.lane/base` and `.lane/verify` after review;
  `.lane/logs` and the two deliverables are the evidence.
