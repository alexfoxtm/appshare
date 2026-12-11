# AppShare 0.7 Mirror Spaces acceptance UI, round 1 of 3

Written 2026-12-11 by the implementation sub-agent. Off-device only: no
device, emulator, install, launch, adb input, live host, keys, signing,
deploy or push. Logs stay outside the repo under
`~/orca/tmp/appshare-mobile-070/mirror-spaces`.

Evidence labels: **[SRC]** read in source at the named commit, **[RUN]**
produced by a command in this pass, **[REC]** stated in an existing receipt,
**[UNVERIFIED]** not checked.

## Verdict

| Question                                                 | Result                                                                                                                                      |
| -------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------- |
| Spaces reach the Mirror UI only from native state        | **YES** - optional `Sources.screen.spaces` plus `canSelectSpaces`; the client never builds an offer [SRC]/[RUN]                             |
| Host offer validated before use                          | **YES** - lowercase-UUID revision, current among 1..32 ordered unique canonical positive UInt64 ids [SRC]/[RUN]                             |
| No id passes through a lossy JS number                   | **YES** - all ids stay decimal strings; UInt64 range is checked as text against `18446744073709551615` [SRC]/[RUN]                          |
| Affordance only when selection can be authorized         | **YES** - real native capability, valid current offer and an owner-bound receiver; otherwise the capsule and row are unchanged/absent [SRC] |
| Tap captures what was displayed                          | **YES** - frozen `{revision, current, space}` at tap time [SRC]/[RUN]                                                                       |
| Handoff re-checks capability and untouched authorization | **YES** - capability still true, revision and current unchanged, space still listed and not current [SRC]/[RUN]                             |
| Internal grant scope exposed                             | **NO** - the handoff is exactly `{kind, revision, space}`; the native owner binds the scope [SRC]/[RUN]                                     |
| Host input implemented or enabled in this lane           | **NO** - no native call or method is added; the stage passes no receiver, so the row is hidden at runtime [SRC]                             |
| Fake success or self-made current display                | **NO** - the current marker comes only from the host offer; no local selection is stored [SRC]                                              |
| Disconnect/Display/Fit preserved on narrow/tabletop      | **YES** - the capsule shortcut exists only on wide layouts; the existing controls and their layout are unchanged [SRC]                      |
| Real Galaxy/iPhone acceptance                            | **UNRESOLVED** - no device may be used; no render evidence exists                                                                           |

## Pins and provenance

| Item                           | Value                                                                                          |
| ------------------------------ | ---------------------------------------------------------------------------------------------- |
| Owned worktree (sole writable) | `/Users/AleksandrSlobodanyuk/orca/workspaces/appshare-fork-lanes-1210/docs-desktop`            |
| Top-level                      | the worktree root itself (`git -C ... rev-parse --show-toplevel`)                              |
| Common git dir                 | `/Users/AleksandrSlobodanyuk/orca/workspaces/appshare-t3-fork-1210/.git`                       |
| Preserved docs branch          | `t3/fork-docs-desktop-1210` = `8fc97a3a15c7b75029a1b044eb389726f27652f3`                       |
| Lane base (exact integration)  | `8c2e517c99fddd9ce00dc98db79c2a0b54cb484f`                                                     |
| Owned branch                   | `t3/appshare070-mirror-spaces`                                                                 |
| Code commit                    | `b443eab983721d03994d121f3ce7fb6e133b59a7`                                                     |
| Pinned native reference        | `612a9efd` in `~/.t3/projects/appshare` (`vendor/sill`, `vendor/sill-android`)                 |
| Design receipt                 | `~/orca/tmp/appshare-mobile-070/design/receipt.md` (Ferry/Screens references, §DisplayPopover) |

Every git command used the explicit form `git -C <absolute path> ...`. No new
worktree was created and the integration branch was not written.

## What the pinned references say

- **Design receipt [REC]:** the capsule is Ferry-inspired (one centred pill,
  Disconnect on the bar, AppShare look). The display sheet lists Screens, then
  Window, then Spaces, then Split at fold. Spaces was omitted in 0.7.0 because
  `Sources` carried no Spaces data; it was to be restored when the module
  contract had it, never faked.
- **`ViewerMirrorState.Spaces` in `Switcher.swift` at `612a9efd` [SRC]:**
  `revision`, `current`, ordered `ids`; `maxCount = 32`; `valid` requires a
  lowercase UUID revision, at most 32 unique ids, `current` among them, and
  every id canonical positive UInt64 (`String(UInt64(id)) == id`).
- **`selectMirrorWorkspace` in `StreamClient.swift` at `612a9efd` [SRC]:**
  requires the live Mirror, an input scope and a listed display. For the shown
  display it requires `spaces.valid`, the same revision, a listed space and a
  space that is not current, then sends a `TrackpadGesture` with
  `gesture: selectSpace`, `space` and `spaceRevision`, scoped to the native
  input grant.
- **Android `showMirrorSpaces` at `612a9efd` [SRC]:** opens the chooser only
  with picture/input available and at least two desktops, and sends the
  selected space only if it differs and the offer is still the same.
  `ViewerModes.selectSpace` emits
  `{gesture:"selectSpace", space, spaceRevision}` with `scopedWindowSwitch`.

## Changed files

All under `apps/mobile/`; no native file, other setting, LAN or pairing code:

- `modules/appshare-mirror/src/types.ts` - optional `Spaces` type; optional
  `Sources.screen.spaces` and `Sources.screen.canSelectSpaces`.
- `modules/appshare-mirror/src/index.ts` - re-export of `Spaces`.
- `src/features/mirror/mirrorSpaces.ts` - validation, capture, confirmation,
  labels and narrow-row metrics.
- `src/features/mirror/mirrorSpaces.test.ts` - off-device fixture.
- `src/features/mirror/MirrorSpacesRow.tsx` - the compact strip.
- `src/features/mirror/MirrorDisplayPopover.tsx` - three optional props and the
  row between Window and Split at fold.
- `src/features/mirror/MirrorControlCapsule.tsx` - one optional wide-layout
  shortcut; nothing else changes.
- `src/features/mirror/MirrorStage.tsx` - one optional `onSelectSpace` prop and
  the gating passed to the capsule and sheet.
- `src/features/mirror/useMirrorSession.ts` - comment only (no API change).

## Wire handoff prepared (not sent)

The JS handoff is narrow by construction:

```ts
type MirrorSpaceSelection = {
  kind: "selectSpace";
  revision: string; // the revision the sheet displayed
  space: string; // canonical decimal UInt64, still a string
};
```

The later owner-bound kind-28 call is the pinned native shape
`{gesture: "selectSpace", space, spaceRevision}` wrapped by the native
`scopedWindowSwitch` grant. The native owner resolves that grant from the
live session; this lane neither accepts nor returns it, so a stale JS value
cannot name a scope. No sender exists in this lane: `MirrorRouteScreen` passes
no `onSelectSpace`, and the stage therefore shows neither the capsule
shortcut nor the sheet row.

## Validation and tap rules

- `validSpaces` mirrors the host: lowercase-UUID revision; 1..32 ids; every id
  canonical positive UInt64 compared as text; ids unique; `current` listed;
  the returned array is a detached copy.
- `captureSpace` refuses an invalid offer, an unlisted id and the current
  desktop, and returns a frozen capture.
- `confirmSpace` returns the frozen handoff only while the capability is still
  true and the live offer has the same revision and current desktop, with the
  chosen id still listed and still not current. Any mismatch returns null and
  the row shows "The Mac's desktops changed. Choose the desktop again." - it
  never marks the desktop as switched.
- Labels number desktops by Mission Control's order, never by parsing an id;
  two ids that collide as JS numbers stay distinct.

## Layout

- Capsule shortcut: only when the layout is wide (`labels`), a valid offer, a
  native capability and a receiver exist. On narrow widths the capsule keeps
  exactly Disconnect, Display and Fit; in tabletop the docked deck is wide, so
  the shortcut can appear without displacing them.
- Sheet strip: a horizontal scroll whose chips are at least 44 pt; a narrow
  window scrolls instead of clipping or widening the popover. The row adds no
  safe-area or keyboard inset of its own - the incumbent popover clamps above
  the keyboard-aware capsule anchor inside the safe area, and its vertical
  scroll keeps the strip reachable.

## Evidence [RUN]

All commands ran in the owned worktree with explicit `git -C` / `cd` paths.
Logs are in `~/orca/tmp/appshare-mobile-070/mirror-spaces/evidence/`.

- **Typecheck:** `apps/mobile`: `effect-tsgo tsrs --noEmit` -> exit 0
  (`typecheck-direct.log`). It prints 24 pre-existing `TS377141` Effect
  schema-brand suggestions elsewhere in the app; none is in a Mirror file.
- **Tests:** `vp test run src/features/mirror --project unit` -> 5 files,
  62 tests passed (`vitest-mirror-all.log`); the new fixture alone is 27 tests
  (`vitest-mirror-spaces.log`).
- **Format:** `vp fmt --check` on the three new files -> clean.
- **Lint:** `vp lint` on the touched files runs after linking the local oxlint
  plugin's dependencies (`lint.log`). The incumbent Mirror files already fail
  `no-low-value-comments` and `no-untranslated-copy`; the new files add only
  those same two rule classes (4 comment-length, 2 copy findings) and no React
  correctness finding. Lint of this feature is not clean at base.
- **Dependencies:** the offline install could not resolve package metadata, so
  the checks reused the sibling worktree's install with the identical
  `pnpm-lock.yaml`; no repo file changed for that.

No screenshots exist or are claimed.

## Physical Galaxy gap

This lane produced no render on a physical Galaxy, or on any device, and used
no emulator. The React Native module still exposes no Spaces capability or
offer, so at runtime the affordance stays hidden even though the model and UI
are ready. The Galaxy's own Spaces button and chooser live in the native Sill
Android app (`vendor/sill-android`), not in this RN fork. Real acceptance -
toolbar fit at 48 dp, dialog behavior, and an actual desktop switch - remains
open until a later native lane exposes the capability and an owner runs it on
hardware.

## Finish line for round 1

- [x] Model validates the host offer exactly, without JS number loss.
- [x] Affordance gated by native capability + valid current offer + receiver.
- [x] Tap capture is immutable; handoff re-checks capability and authorization.
- [x] Handoff is narrow; scope stays native; no host input enabled.
- [x] No fake success or self-made current display.
- [x] Existing Disconnect/Display/Fit preserved on narrow/tabletop.
- [x] Off-device fixture, typecheck and Mirror tests run.
- [ ] Physical Galaxy / render acceptance (blocked: no device, no native Spaces).
