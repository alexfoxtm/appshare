# Receipt: AppShare 0.7 mobile candidate

Date: 2026-12-14. Candidate branch: `t3/assembly3`, base commit `0c7791f7` (plus this
receipt commit). Local only until pushed to the fork branch `t3/appshare-0.7`.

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

Not included: the Mac-host-only lanes (Sill/AppShare menu parity, stage lock, adaptive FPS) and the
remaining unmerged parity rows; those are separate product surfaces or still under review.

## Verification at the candidate

- Full mobile suite (`vp test run --project unit --project react`): **405 passed, 3 skipped, 0 failed**
  (57 files), unchanged across the pinch/frame-stats resolution and the iOS classifier merge.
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
