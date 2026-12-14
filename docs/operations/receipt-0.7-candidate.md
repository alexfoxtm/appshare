# Receipt: AppShare 0.7 mobile candidate

Date: 2026-12-14. Candidate branch: `t3/assembly3`, base commit `0c7791f7` (plus this
receipt commit). Local only until pushed to the fork branch `t3/appshare-0.7`.

## Composition

The candidate is the mobile 0.7 line assembled in verified rounds from:

- the serial stack: Fit/Fill `dd977151` -> A16 `e4e1d716` -> input modes `af9e51d9` -> A17 `c262bcfe`;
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
- The signed Apple IPA (`9242418b…`, build 334) and the signed Android 335 APK (`f023dc9c…`) are
  separate artifacts; installing them is a device step.
