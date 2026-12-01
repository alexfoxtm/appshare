# TB-23 · Smooth iPad keyboard refits

## Round 1 diagnosis

The scoped viewer on build 18 fitted the Mac window correctly after the keyboard settled. The simulated renderer reproduced an abrupt size change at format hand-off. On a 1032 × 1288 pt pane with a 454 pt inset, the display layer switched between 1196.48 pt and 806.25 pt heights in one refresh. TB-22 copied the previous width and top edge into the animation start but calculated its height from the incoming aspect. It also removed the last image as soon as the new format arrived. The recorded baseline occasionally flashed black before the replacement picture was shown.

At 5×, switching the SwiftUI zoom anchor produced another approximately 910 pt step before the new format. At the bottom pan limit, the soon-to-be-replaced short picture could move above the viewport for the remainder of the wait. Repeated layouts of an unchanged target did not restart the baseline animation.

## Round 1 changes

- Animate from the current presentation on both axes. The image can briefly stretch while the new shape settles. The endpoint remains the existing whole-image fit. Reduce Motion applies the new geometry immediately.
- Keep the preceding image across a size change within the same admitted iPad window scope. Continue clearing for a new source or lock. Fit the display layer to the picture so the hand-off does not expose new letterboxing between a sample and its layout update.
- Express the zoom anchor as an animatable translation and keep the old short frame covering the viewport while the taller one is in flight, if the zoom is sufficient. Normalize taps and pointer coordinates against the presented picture and overlay.
- Continue sending the same viewport shape with the same debounce. The deadline, unanswered-frame tracking, click gate, focus policy, wire format and host refit path keep their existing behavior.

## Round 1 verification

The iPad Pro 13-inch (M5) simulator ran both revisions with a DEBUG-only synthetic HEVC feed through the production scoped viewer and decoder. The recorded show step fell from 389.9 to 43.2 pt per refresh and hide from 391.6 to 49.9 pt. The baseline at 5× briefly went black at the bottom pan limit. The final portrait matrix recording had no black frames in the sampled upper pane. The input probe measured up to 227 pt of misalignment at 2× during baseline show and 0 pt after the fix. Both revisions held the last short frame through the configured refit delay.

The full matrix, per-frame logs, recorded video, fixture source and unsigned Release build log are in `~/orca/tmp/appshare-ipad-keyboard-smooth/`. Standard simulator keyboard toggles returned zero-height notifications, so the matrix used synthetic docked, floating, split and bar notifications. Device-panel rotation did change the simulator orientation while a synthetic docked notification was active. The physical iPad still needs to verify keyboard motion, true Mac refit and decode timing, focus, hardware input and the perceptual effect of the brief aspect interpolation.

The offline suite passed all 114 checks. Keyboard-transition passed 955 assertions and keyboard-fit passed 1,059. Both caught 23 of 23 mutants. The other requested suites passed stream-zoom (107), viewport-bounds (95), pointer-control (169), touch-hold (52), phone-keyboard-lift (184), phone-portrait (453) and full-screen (101,602).

The unsigned arm64 iPad Release build succeeded with `CODE_SIGNING_ALLOWED=NO`. Its bundle reports build 18.

## Upstream and build

`upstream-sill/main` still points at the pinned `22ab5a3e`. The named keyboard branches are ancestors of it. The old divergent `fit-by-default` branch concerns the default Mac fit policy, and the newer virtual desktop commits concern a separate display backing. No upstream code was ported.

`CURRENT_PROJECT_VERSION` is 18. A separate metadata-only 18→19 commit can be made on top of the reviewed tip when Alex approves installation.

## Round 2

The scoped iPad viewer now applies zoom translation and picture fitting in one UIKit animation. Each retarget starts from the presented picture edges. The reported keyboard timing takes priority while the keyboard is moving. The waiting picture's transformed top stays at the viewport top while the picture is short, then clamps continuously as the picture grows past the viewport. The cursor has its own layer at device size, and the IME label follows the presented picture's intersection with the input overlay.

A sibling grant clears the image and decoder state on the render queue before handling the new grant's parameters. Identical parameters within a grant still deduplicate. A replacement description gates new presses until the renderer can enqueue the first usable keyframe. An overdue replacement enters existing keyframe recovery. An unanswered fit with no replacement description still opens input at one second and remembers the fixed size for later toggles.

A fresh docked-keyboard endpoint is sent after a one-refresh coalescing interval. Non-keyboard pane changes retain the 250 ms debounce. A quick replacement can finish inside the keyboard's motion interval. With no parameters after one second, a fixed window and a slow resizing window have the same signals. The fixed-window fallback therefore still runs. A 1.2 s reply can produce a subsequent resize. The Mac host runs AX settling and restarts capture on a changed size, so it can also deliver the first new sample after the keyboard settles.

### Round 2 evidence

The recorded `fa58f660` baseline shows a 132.69 pt overshoot before format arrival at 5× hide. The offline replay of the production clamp measured a 769.35 pt step at 1.597× to 1.598× before the edit and 0.42 pt after it. The CoreMedia queue replay with a display recorder kept A visible in the baseline after switching to grant B with identical HEVC sets. With the fix it held a blank image until B's keyframe. The same replay observed a recovery request for a stalled replacement. The pure transition checks cover the one-second gate, a reversal while the decoder waits, and the fixed-window fallback.

The previous recordings, round-two replay source and results, and unsigned simulator fixture builds are under `~/orca/tmp/appshare-ipad-keyboard-smooth/round2/`. The explicit no-install instruction kept the new fixtures uninstalled, so round-two compositor pacing, blank-frame counts, cursor/IME tracking and tap alignment await a rendered run. The physical iPad also needs to verify its native keyboard behavior, 120 Hz pacing and live AX/capture latency.

The unsigned device Release build reports `CFBundleVersion=18`. The Release executable passed the fixture-marker scan.

Round 2 passed all 114 checks in `run-all.sh`. Mutants caught were keyboard-transition 26/26, keyboard-fit 23/23, stream-zoom 30/30 and pointer-control 33/33.

## Round 3

### Round 2 simulator verification (`95975bab`)

Running the full 11-scenario synthetic iPad Pro 13-inch (M5) simulator matrix on `95975bab` measured rendered motion for the first time and caught both remaining ranked causes and a Round 2 regression:

- **Cursor lag regression (Round 2 L2)**: moving `cursorLayer` to a sibling layer updated from `CADisplayLink` lagged one refresh behind CoreAnimation's presentation layer, producing 15.4–27.6 pt cursor hotspot error at 1× and 100.2–177.3 pt at 5× during animated transitions.
- **1.0 s timeout narrow-then-widen & gratuitous Phase-1 nudge (#3)**: `show-1.2`, `zoom5-show-1.2`, `rm-show-1.2` and `rot-landscape-show-1.2` shrank into a pillarbox at +1020–1025 ms and widened back at +1223–1252 ms; `hide-0.1`/`hide-1.2` nudged upward (`y: 13.88 → 0`) before reversing downward.
- **Rapid-reversal & grid-snapped false timeout (#6)**: `rapid-hide-show` failed the 2 px `matchesFit` check on `640×500` and stalled for a 1.0 s timeout jump at +1111.6 ms.
- **`unanswered` minimum-height leakage**: a 54 pt `hardware-bar` timeout set `unanswered = 640×742` unconditionally, causing a subsequent full docked keyboard (`zoom5-show-0.1`, 454 pt inset) to skip waiting and narrow-then-widen.
- **Pinch during in-flight keyboard animation**: restarting `UIView.animate` from the 1-frame-lagged presentation layer on every 60 Hz pinch update stalled vertical progress and teleported 216.7 pt when `animationEnd` expired.
- **Rotation with docked keyboard (#10)**: rotating portrait → landscape while a docked keyboard was active dropped `kbInset` to `0` on the stale portrait keyboard rect and sent a spurious full-height `1376×944` viewport before the landscape keyboard arrived.
- **Viewport coalescing latency**: the 1/60 s sleep sent keyboard endpoints at 20–28 ms instead of under 20 ms.
- **Sibling grant `.parameterSets`-before-`.windowList` race (#7)**: clearing the decoder on `.windowList` after early parameter sets dropped the subsequent keyframe until a fresh `.keyframeRequest` reply arrived.

### Round 3 changes

Client (`vendor/sill/iOSClient/`):
- **`StreamFit.swift`**: raised `Transition.timeout` to 2.0 s so 1.2 s responders settle in one motion with zero narrow-then-widen while keeping the `unanswered` fast-path for genuinely fixed windows and M3's `replacementPending` tap gate; preserved `waitRestTop` during same-pane waits (eliminating Phase-1 nudges and 1× show/hide reversals while keeping pinch-sweep continuity); tracked the last settled `(pane, frame)` pair so rapid reversals back to an already-settled pane (including grid-snapped iTerm2 frames) clear the wait immediately; scoped `unanswered` by requested fit height so a small hardware-bar timeout never suppresses waiting on a full docked keyboard; added pure `isStaleRotatedDockedKeyboard`.
- **`HEVCDisplayView.swift`**: hosted `cursorLayer` inside a sibling `cursorView` animated in the exact same `UIView.animate` transaction as `picture` (preserving zero cursor stretch while restoring 0.00 pt hotspot accuracy on every vsync); advanced in-flight `zoomOnly` pinch continuations from monotonic wall-clock progress instead of restarting from the 1-frame-lagged presentation layer; floored `replacingFormat` duration at 0.16 s when `keyboardRemaining` is tiny so late replies never snap; kept `replacementRecoveryDelay` at 1.0 s; synchronized format-replacement keyframe enqueue with the main-thread layout commit via a FIFO-ordered buffer (`sampleOrderLock` / `deferredSamples`).
- **`InputOverlay.swift` & `StreamScreen.swift`**: recorded `frameScreenSize` on keyboard notifications and suppressed spurious inset-0 viewports while `hasStaleRotatedDockedKeyboard` is true (flushing once the rotated keyboard or hide arrives); switched fresh docked keyboard endpoints to next-MainActor-tick coalescing (`delay: 0`), cutting viewport send latency to 2–8 ms.

Host (`vendor/sill/Sources/SillHost/`, zero wire-format changes):
- **`WindowRestore.swift` & `StreamCoordinator.swift` (#2a)**: added pure `alreadySettled` and `SettleStepper` to skip the unconditional settle sleep when live window bounds already match the AX read-back and target size, and lowered async resizer polling from 40 ms to 15 ms (`settleMaxPolls = 20`, `iTermSettleMaxPolls = 40`, preserving iTerm2's double-verified settle checks).
- **`EncoderMailbox.swift`, `HEVCEncoder.swift` & `StreamCoordinator.swift` (#2b)**: added pure `EncoderMailbox.forcesKeyframe(requested:swappedSession:frameID:)` forcing frame `#1` of every fresh `HEVCEncoder` as an IDR keyframe with drop retry, and removed the redundant post-start `encoder?.requestKeyframe()` at the end of `restartScopedCapture`.
- **`ScopedPublication.swift` & `StreamCoordinator.swift` (#7)**: added staged `activate(_:video:)` / `activateVideo(_:)` gating `.parameterSets` and `.frame` until after `sendScopedCatalog()` queues `.windowList`.

### Round 3 evidence

Artifacts are in `~/orca/tmp/appshare-ipad-keyboard-smooth/round3/` (`r2-*` on `95975bab` vs `r3-*` on the round-3 fix). Across the full 11-scenario matrix (`r3-matrix.log`, `r3-reduce.log`, `r3-rotation.log` and 60 fps recordings):
- Viewport send latency fell from 20–28 ms (`95975bab`) to **2–8 ms**; 0.1 s replacement start fell from 126–131 ms to **103–113 ms**.
- Cursor hotspot error fell from 15.4–27.6 pt (1×) and 100.2–177.3 pt (5×) to **0.00 pt** across all scenarios.
- Pre-format reversals fell to **0** across all 1× and 5× show/hide cases; 1.2 s narrow-then-widen fell to **0** across portrait, landscape, 5× and Reduce Motion; rapid-reversal and grid-snapped reversal timeout jumps fell to **0** (0.0 pt motion).
- Rotation with an active docked keyboard sent **0** spurious inset-0 viewports (`vps=[]`) before the landscape keyboard update.
- Same-grant video scan recorded **0** black frames across all resizes, stalls, zooms and Reduce Motion; sibling-grant switches blanked Window A cleanly with **0** stale Window A frames.
- Tap error was **0.00 pt** everywhere with **0** taps accepted during the 2.0 s keyframe stall.

Unsigned builds: Mac host `swift build --product SillHost --product SillMenuBar` passed; unsigned arm64 iPad Release build at `CFBundleVersion=18` passed (`sha256=897ae53d0559092bc6c0c84a2effe96080153019a3f4183cccef009925d5a467`, 0 fixture markers, 0 CodeSign steps).

Pure checks: `run-all.sh` passed 114/114 (113 across four disjoint parallel shards plus `window-restore` 41,956 checks). Mutant suites: `keyboard-transition` 994 checks / 31 of 31 mutants, `keyboard-fit` 1,059 / 23 of 23, `stream-zoom` 107 / 30 of 30, `pointer-control` 169 / 33 of 33, `scoped-window-switch` 57 / 4 of 4, `encoder-mailbox` 38,260 / 29 of 29, and `window-restore` 41,956 / 104 of 104. Targeted checks passed: `viewport-bounds` (95), `touch-hold` (52), `phone-keyboard-lift` (184), `phone-portrait` (453), `full-screen` (101,602), `test-host` (146) and `keyframe-recovery` (95).

Proposals not implemented (deferred due to risk/scope): off-main-actor `VTCompressionSession` creation overlap (H-P2), dual-`SCStream` teardown overlap (H-P3), and `SCStream.updateConfiguration` for width/height refits (H-P6, blocked on macOS 27 wedge verification). Physical iPad acceptance still needs to confirm real software keyboard curve/pacing at 120 Hz, live AX/capture round-trip latency across native and Electron/iTerm2 windows, physical rotation keyboard continuity, and real touch/Pencil/trackpad interaction.

## Round 4 (Astra round-3 findings)

### Round 4 changes

Client (`vendor/sill/iOSClient/`):
- **Scoped overlay gestures (H1 — `InputOverlay.swift`, `StreamScreen.swift`)**: removed the zero-rect `readVideoRect` callback on the scoped iPad overlay and replaced all `videoRect` gesture reads (`dividerLanding`, `zoomTouch`, `scrolled`, `startMomentum`, `scriptTap`, `scriptScroll`, `compositionAnchor`) with a single `presentedVideoRect` property (applying zoom exactly once when `readPresentedVideoRect` is absent, and guarding `width > 0 && height > 0` before dividing or hit-testing).
- **Single-queue sample gating & bounded buffering (H2 — `StreamFit.swift`, `HEVCDisplayView.swift`)**: added pure `StreamFit.SampleGate<Sample>` with `(grant, format)` generation tokens and a bounded pending queue (`maxPendingSamples = 16`, `maxPendingBytes = 8 MiB`). `HEVCDisplayView` now owns `sampleGate` exclusively on `activeRenderQueue` so 100% of `displayLayer.enqueue`, `flush`, and `flushAndRemoveImage` calls serialize on one queue; main thread validates a tiny `generationLock`-protected `latestGeneration` before updating `pointerVideoSize`/`fitTransition`/size callbacks and posting `drainPendingReplacement(for:)` back to `activeRenderQueue`. Overflow drops the pending batch, advances format generation, restores `pendingFormatSize`, flushes the layer, and triggers `onNeedsKeyframe?()`.
- **Pinch overlapping format replacement (M1 — `StreamFit.swift`, `HEVCDisplayView.swift`)**: added pure `StreamFit.continuedAnimationRect(...)` interpolating both origin and `(widthScale, heightScale)` monotonically so a 60 Hz pinch sweep overlapping an active format replacement never snaps width or height.
- **Moving pointer synchronization during refit (M2 — `HEVCDisplayView.swift`)**: pinned `pictureLayer` and `cursorView.layer` `UIView.animate` animations to the same explicit `beginTime = pictureLayer.convertTime(now, from: nil)` and `fillMode = .both`; `placeCursor()` now mirrors `activePictureAnimation()` (`position`/`transform`) with the exact same `beginTime`, duration, timing curve/spring, and `animationStartRect -> pictureTarget` endpoints.
- **Rotation screen tracking & withheld viewport flush (M3 — `InputOverlay.swift`, `StreamScreen.swift`)**: made `KeyboardFrameMonitor.frameScreenSize` `@Published` (updated atomically with `frame` from `note.object as? UIScreen`, then `holder?.window?.windowScene`, then key/active window scene); `measureScopedFit(..., flushWithheld: true)` now compares against the last sent `lastScopedViewport` for the current session so clearing stale rotation suppression flushes even when `scopedFitSize` already matched.

Host (`vendor/sill/Sources/SillHost/`, zero wire-format changes):
- **Consecutive unchanged polls for off-target settle (M4 — `WindowRestore.swift`)**: `WindowRestore.SettleStepper` now tracks `stablePolls` (resetting to 0 on any bounds change) and requires `stablePolls >= minUnchangedPolls` (3) before accepting any off-target bounds (original or intermediate).
- **Usable IDR keyframe guarantee (M5 — `EncoderMailbox.swift`, `HEVCEncoder.swift`)**: replaced the `frameID == 1` heuristic with `needsUsableKeyframe` (starting `true` on a fresh session and reset by `noteSessionSwapped()`), cleared only by `noteEncodedOutput(isKeyframe:hasParameterSets:deliveredPayload:)` after sync check, parameter-set extraction, and `CMBlockBufferCopyDataBytes == noErr`; `submit` calls `retryKeyframe()` when a forced frame fails to deliver a usable IDR.

### Round 4 evidence

Artifacts are in `~/orca/tmp/appshare-ipad-keyboard-smooth/round4/` (`r4-matrix.{log,mp4,analysis.json}`, `r4-matrix-report.txt`, `r4-reduce*`, `r4-rotation*`, `run-all-shard{1..4}.log`, `mac-build.log`, `release-verification.txt`).
- **H1 real overlay gestures (`overlay-gestures`)**: `InputOverlayView.scriptPinch(factor: 2.0)` moved `presentedVideoRect` width `1032.0 -> 2064.0 pt` (`height = 2392.95 pt`, zoom applied once); at 2× zoom, continuous finger scroll delivered `10` events (`fingerSumDy = 0.03761` vs `0.03343` drag + momentum coast), trackpad delivered `6` scroll events, wheel delivered `5`, divider hit-testing accepted on-divider (`divOn = true`, `divW = 2064.0`) and rejected off-divider (`divOff = false`), and `scriptPinch(factor: 0.5)` restored `1.0×`.
- **H2 single-queue FIFO & clear-during-drain (`repl-with-deltas`, `clear-during-drain`)**: `repl-with-deltas` drained the `640×470` IDR keyframe (`8324 B`) followed strictly by all 7 P-frame deltas (`4156 to 2628 B in enqueue order`) on `renderQueue` with zero deltas before keyframe; `clear-during-drain` fired `clear()` while Grant A's replacement batch was pending and enqueued only `grant=5, fmt=35` (Grant B, blue) afterwards with zero stale Grant A samples.
- **M1 pinch overlapping format replacement (`pinch-overlap-repl`)**: real `InputOverlayView` 28-step pinch (`1.0× -> 2.26×`) overlapping a 0.15 s `640×500 -> 640×742` replacement interpolated both axes, with a 124 pt height step between refreshes after normalizing width to 1,032 pt. Measured tap and visible cursor error were `0.00 pt`.
- **M2 moving pointer (`moving-pointer-show`, `moving-pointer-hide`, `zoom5-show-0.5-movep`)**: 60 Hz moving-pointer sweeps across 1× show, 1× hide, and 5× zoomed 0.5 s show measured **0.00 pt** cursor hotspot error on all 288 visible-pointer samples.
- **M6 disjoint Grant A/B fixture (`instrument_r4.py` + passthrough video scan)**: exact `trim=end_frame=8` encoded 8/8 decode-verified pure red Grant A frames and 8/8 decode-verified pure blue Grant B frames with byte-for-byte identical HEVC parameter sets; passthrough scan of `r4-matrix.mp4` verified `black -> red (70) -> black (540 ms) -> blue (76) -> black -> red (67) -> black (557 ms) -> blue (365)` with zero stale red frames across both normal and parameter-sets-first grant switches and `clear-during-drain`.
- **Checks & mutants**: `run-all` passed **114/114** across 4 disjoint shards (`keyboard-transition` 1,028/1,028, `keyboard-fit` 1,059, `stream-zoom` 107, `pointer-control` 169, `scoped-window-switch` 57, `encoder-mailbox` 38,270, `window-restore` 41,964). All 7 mutant suites passed **267/267**: `keyboard-transition` 38/38, `keyboard-fit` 23/23, `stream-zoom` 30/30, `pointer-control` 33/33, `scoped-window-switch` 4/4, `encoder-mailbox` 33/33, `window-restore` 106/106.
- **Unsigned builds**: Mac host `swift build --product SillHost --product SillMenuBar` passed (`mac-build.log`); unsigned arm64 iPad Release build at `CFBundleVersion=18` passed (`release-verification.txt`: `sha256=3c4569796455cf99952133b6d3dffa0306b6de76beafee3f`, 0 fixture markers, 0 CodeSign steps). Physical iPad acceptance remains pending Alex's approval.


## Round 5

- The iPad retains the prior picture and gates new presses while a replacement keyframe is buffered. The first keyframe and the deltas share the 8 MiB limit. The render queue reports recovery only after the replacement batch enters the display layer. Overflow requests another keyframe. If a flush invalidates a pending size report, the next keyframe reports the format size for the current generation.
- Pinch and pan update the parent view without restarting a running picture animation when its fitted geometry is unchanged. The cursor continues to track the presented picture at device size.
- The Mac polls up to 40 times at 15 ms and uses the existing refit-failure path if the bounds never settle. Missing bounds cannot count as a settled read. A retiring VideoToolbox session's callback cannot satisfy the new session's initial keyframe requirement.

The four saved round-five check shards cover 114 distinct suites. The simulator trace at `~/orca/tmp/appshare-ipad-keyboard-smooth/round5/` measured a 50.12 pt maximum height step during pinch at the same normalized width. The overflowing delta batch accepted zero new inputs over 22 sampled refreshes and input resumed after the recovery keyframe. These measurements precede the Sol changes to recovery notification and size reporting. The fresh unsigned build, mutation reruns and extended simulator evidence are recorded separately under `~/orca/tmp/appshare-ipad-keyboard-smooth/round5-sol/`. Physical iPad acceptance remains pending.
