# Mirror view-only pins

Two regression pins guard the view-only removal (`t3/viewonly-remove`,
`6d044e52`): the Display card no longer states a Control/View-only input
mode — input affordances come from the live control grant alone — while the
Mac's consent, the control lease, and the no-grant refusal paths stay.

## The pins

- `viewOnlyRemoval.pin.test.ts` — asserts no user-selectable view-only
  identifiers remain in the mobile mirror source: the removed
  `mirrorControlLabel` module (and its `MirrorControlLabel` types),
  `describeControlLabel`, the `ControlAccessLabel` chip, the `controlLabel`
  prop, and their `mirrorControlCopy` copy. It scans the source files under
  `apps/mobile/src` (pin files excluded), not a snapshot, and it also asserts
  the deleted label module and its vectors stay deleted.
- `viewOnlyEnforcement.pin.test.tsx` — asserts the enforcement that the
  removal must keep: the initial share request still sends control:false (the
  route share carries no control flag; iOS and Android default the
  viewer-mode request to false, and only the deliberate control ask carries
  the consent marker); input requires the armed control lease (key taps,
  input-mode selects, and the keyboard intent resolve only on the exact
  active presentation); and a no-grant session sends no key or pointer (no
  key row, no input-mode switch, no keyboard, no ask). The behavioral cases
  reuse the `useMirrorSession` test shape (fake `AppShareMirror` module,
  real hook); the wire defaults are asserted as source invariants on the
  native session, which owns the `control` bit.

## Status

- Removal branch `t3/viewonly-remove @ 6d044e52` is **not** merged into this
  lane (`t3/viewonly-pin`).
- The removal pin is therefore **skipped with its pending reason** (it passes
  only after the merge). Skipping is deliberate: the pin is written against
  the intended end state, and it must not pass vacuously while the old
  identifiers are still present.
- The enforcement pin runs always: its end state is identical before and
  after the removal.

After the removal merges, the removal pin runs for real with no edits — do
not delete the `skipIf` gate, it is the pending marker. If the removal is
ever reverted, the removal pin fails and names the reintroduced file, line,
and identifier.
