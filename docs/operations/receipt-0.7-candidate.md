# Receipt: AppShare 0.7 mobile candidate

Date: 2026-12-14. Candidate branch: `t3/assembly4`, base commit `9f5d67da` (plus this
receipt commit). Push target is the standalone repo `alexfoxtm/appshare` (GitHub reports
fork:false, parent:null — the local remote name `fork` is only the user's name for it);
the `0.7.0` branch there is at `9f5d67da`.

## Composition

The candidate is the mobile 0.7 line assembled in verified rounds from:

- the serial stack: Fit/Fill `dd977151` -> A16 `ea5d2c6d` (the `e4e1d716` patch rebased;
  adaptation: `realCapsule` in the A16 test fixture, absent upstream) -> input modes `af9e51d9` ->
  A17 `297182d0` (the `c262bcfe` patch rebased; adaptation: `mountPicture` also waits on
  `session.sources.unavailable` so an unavailable source retires the picture instead of
  covering the recovery panel);
- the galaxy-335 product line on top of A17: quality `aa625762` (merged at `1b72f2ba`),
  A15 Terminal suspension `9792edc2` (merged at `25ffb738`), and host-focus/IME `b07919e7`,
  `660290b4`, `df3cb42c` (merged at `9e3e2762`, `3d4fdf58`, `3345b8b8`);
- round 2: pinch iOS `dddb64a0`, pinch Android P0 `d9c7d953`, version matrix `569e5b32`;
- round 3: path record `bcd62aab`, shared keyboard state `621dc076`;
- round 4/5: pinch smoothness `2b26e262` + frame stats `88cdd70c` (conflict resolved by hand, reviewed
  behavior kept) and the iOS two-finger classifier `454473d4`.
- round 6 (assembly4): viewonly-label `643ab2e2`, guided-diagnosis `65bf8813`,
  setup-checklist `80f4798f`, key-row `b778f19b` then `83a5f595`, window-list `40ca5cb9`
  then `b370d01b`, parity-rows `1d75bc51` then `ad386996`, parity-exit `4f2a4dd7` then
  `af0180ff`, input-readback `d5af5317`, parity-retry `192b750c` then `37947925`,
  deck-seam `eb7e6151`, plus the tuck test `72b01187` (platform tuck minimum in the 39 pt case).
- round 7 (assembly4): reduce-motion `feebc2ed` (zoom honors the platform reduce-motion
  preference; old Fit/Fill harness pins known-off), network-docs `c99f4979`, fps-preference
  `3e1d2a5e`, touch-parity `d0864869`, orientation-wiring `4b55bc12`.
- round 8 (assembly4): entitlements fix `732c1d25` (drop `associatedDomains`, remote push off;
  applied onto assembly4 as cherry-pick `ad337175`).
- round 9 (assembly4): relayout-coalesce `aa706803`, fold-parity `ae1b3676`, a11y-tests
  `a56b2bc4`, sharpness-lift `cd0a6852`, terminal-persist2 `02f623f3` (merged at `67e26bf1`,
  `e68af36c`, `f319eb2f`, `eed4cbc8`, `9f5d67da`).

Parked, not merged: terminal-persist `a7adb3b4` — superseded by terminal-persist2 `02f623f3`;
HEAD keeps the paired-Mac Terminal alive across navigation via the new lane. Control-consistency
`b7c7ab6b` — superseded, not merged.

Not included: the Mac-host-only lanes (Sill/AppShare menu parity, stage lock, adaptive FPS);
those are separate product surfaces.

## Verification at the candidate

- Full mobile suite (`vp test run --project unit --project react`) at assembly4 HEAD `9f5d67da`:
  **553 passed, 3 skipped, 0 failed** (70 files).
- Mirror suite at the candidate: **398 passed** (34 files).
- Android Kotlin harness at the assembly: **48/48**; `MirrorPinchGestureTest` 20/20;
  JS mirror suite 202/202; Swift pinch transform and gesture probes PASS.
- Version-matrix tests: 14 OK.

## Not verified

- Any real-device behavior: pinch feel, 120 Hz engagement, frame stats, TalkBack/VoiceOver,
  fold/rotation layout. The Galaxy is not connected to this coordinator.
- Device artifacts, stated as they are: the exported IPA `9242418b` was successfully
  installed on the MJ iPad and iPhone Duo as build 334. The AppShare artifact store still
  holds an older signed archive (`732c1d25`, CFBundleVersion 1, no IPA exported), and
  `ipad.txt` only records the allocated 334 — so the store does not reflect what is
  actually installed on the devices.
- The signed Android 335 APK (`f023dc9c…`) is built from source `3345b8b8`, i.e. before
  rounds 2-5, so it does not include the round 2-5 fixes. Installing it is a device step.

## Review records

- Astra 6.3 review, reviewer model `codex gpt-6.3-astra`: **PASS** for `t3/pairing-design`
  @ `f67685e4` (one vacuous-test note, handled by the lane owner).
- Astra 6.3 review, reviewer model `codex gpt-6.3-astra`: **PASS** for `t3/pairing-design`
  @ `ca6730a5` (one pre-existing vacuous checklist test noted, out of this diff).
- Grok Build (`cursor grok-4.7`): **SHIP** for the auto-keyboard set - Mac `b54daf85`,
  Android `e5c31813`, iOS `db9e6f1c`; pushed as `691c5010`.
