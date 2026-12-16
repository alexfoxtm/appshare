# Mirror view-only pin

One regression pin guards the view-only removal (`t3/viewonly-remove`,
`6d044e52`): the Display card no longer states a Control/View-only input
mode — input affordances come from the live control grant alone. The
enforcement that stays (the Mac's consent, the control lease, and the
no-grant refusal paths) is covered by `useMirrorSession.test.tsx`.

A paired client now controls by default: the phone asks for control by itself
whenever the Mac offers it, and no Request control button or menu row exists.
The Mac withholds control after **Stop Control** until it allows it again or
the phone reconnects. When the Mac says another device has control, the phone
waits for its own person: a touch, a key or a Mirror opened by hand takes it.

## The pin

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

## Status

- The removal (`t3/viewonly-remove @ 6d044e52`) is merged into this lane.
- The pin always runs: a reintroduced identifier fails it, it never skips.
