# Mirror view-only pins

Two regression pins guard the view-only removal (`t3/viewonly-remove`,
`6d044e52`): the Display card no longer states a Control/View-only input
mode — input affordances come from the live control grant alone — while the
Mac's consent, the control lease, and the no-grant refusal paths stay.

A paired client now controls by default: the phone asks for control by itself
whenever the Mac offers it, and no Request control button or menu row exists.
The Mac withholds control after **Stop Control** until it allows it again or
the phone reconnects. When the Mac says another device has control, the phone
waits for its own person: a touch, a key or a Mirror opened by hand takes it.

## The pins

- `viewOnlyRemoval.pin.test.ts` — asserts no user-selectable view-only
  identifiers remain in the mobile mirror source: the removed
  `mirrorControlLabel` module (and its `MirrorControlLabel` types),
  `describeControlLabel`, the `ControlAccessLabel` chip, the `controlLabel`
  prop, and their `mirrorControlCopy` copy. It also asserts the removed
  `Request control` affordance (`requestMirrorControl`,
  `canRequestMirrorControl`, `onRequestControl`) appears in no source file.
  It scans the source files under `apps/mobile/src` (pin files excluded), not
  a snapshot, and it also asserts the deleted label module and its vectors
  stay deleted.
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

- The removal (`t3/viewonly-remove @ 6d044e52`) is merged into this lane.
- The removal pin always runs: a reintroduced identifier fails it, it never
  skips.
- The enforcement pin runs always: its end state is identical before and
  after the removal.
