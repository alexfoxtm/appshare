# Android Mirror input latency: no-op samples reserve no wire turn

- Worktree: `/Users/AleksandrSlobodanyuk/.t3/worktrees/appshare-t3-fork-1210/t3-fbe5b8f7-8ca4703a91113e66`
  (branch `t3/android-mirror-input-latency`)
- Read-only source: `~/orca/workspaces/appshare-07-push` (HEAD `1e3305cd` plus its
  uncommitted working tree). Only read, never edited. Its concurrent edits are
  the base, not something this lane touched.
- Compare base: the worktree was created at `c4af2a57`, which predates the
  Android control-input path entirely, so the lane first fast-forwarded its own
  branch to `1e3305cd` (`t3/push-07`) and then made one local alignment commit
  `d0938186` whose tree is exactly `f7f68ed4` (the read-only snapshot of the
  reference working tree). Everything below is `git diff f7f68ed4`.
- No install, device, app build, delegation or push. One `git fetch --all`
  updated remote-tracking refs only; no branch or worktree outside this lane
  changed. The only build is the module's small offline JVM Gradle suite in
  this worktree.

## The path and its waits

One real pointer sample travels:

`AppShareMirrorView.onTouchEvent` (`AppShareMirrorView.kt:1039`) ->
`movePointer` (`:1639`) / `commitControlStroke` (`:1631`) / `releasePointer`
(`:1668`) -> `MirrorSession.sendControlPointer` -> `submitControlEvent`
(`MirrorSession.kt:2802`) -> `enqueueWriteLocked` (`:3311`) -> the serialized
`wireTurn` chain (`:3335`) -> `MirrorLiveSocket` (one active + one queued
transport write, `MirrorLiveTransport.kt:225`).

One real key edge travels:

`MirrorControlInputConnection.sendKeyEvent` (`MirrorControlInputConnection.kt:72`)
or `AppShareMirrorView.onKeyDown/onKeyUp` -> `handleControlKey` ->
`MirrorSession.sendControlKey` -> `submitControlEvent` -> the same chain.
`sendControlKeyTaps` (`MirrorSession.kt:2723`) is the batched IME/delete form.

Waits found on the path, and what was done with each:

- **Wire-turn serialization (`previous?.join()`, `MirrorSession.kt:3337`).**
  Kept. This is the ordering guarantee: each packet is admitted, fenced and
  written only after the previous one finished, and the commit re-checks
  authority. Pipelining into the transport's one queued slot was considered
  and rejected: dependent writes (a key up behind its down, a release behind
  its press) authorize against state the previous commit publishes, so moving
  them earlier would refuse real releases or send staler samples.
- **Transport queue (`queue.trySend`, `MirrorLiveTransport.kt:369`).** Kept.
  Capacity 1 plus the wire turn means at most one active and one queued write,
  and a third is refused instead of buffered.
- **Liveness probe (`claimPacket`, `MirrorLiveTransport.kt:450`).** Kept. An
  application write waits for an in-flight ping only to keep the byte stream
  whole; the probe is single, has its own expiry and never takes a queue slot.
- **Press buffer / hold timer (`AppShareMirrorView.kt:1631`).** Kept. A down
  waits for lift, slop or the 0.5 s hold so a tap is down+up atomically and a
  two-finger gesture never presses the Mac first. That wait is the gesture's
  meaning, not queue overhead.
- **Commit authorization on the writer thread (`authorize`, inside
  `MirrorLiveTransport.writeOne`).** Kept. It is the authoritative lease check
  closest to the bytes.
- **Extra Main turn in input admission (`scope.launch(Dispatchers.Main)` in
  `submitControlEvent`/`sendControlKeyTaps`).** Considered and not changed.
  `scope` is already `Dispatchers.Main.immediate`, so the explicit `Main`
  forces one redundant post, but running the block inline would also run the
  failure-path callbacks (`closeConnectionLocked` -> `onCapturePointerRelease`,
  `onShareEnded`) re-entrantly inside touch dispatch, and that is not proven
  safe offline. Recorded, not changed.
- **The one provable waste: samples that change nothing.** A move that
  repeats the position the pointer already holds, and a scroll with zero
  displacement, each reserved a full wire turn. Behind a slow write they are
  exactly what makes the next real sample wait.

## What changed

`apps/mobile/modules/appshare-mirror/android/src/main/java/expo/modules/appsharemirror/MirrorSession.kt`
(+16):

- `MirrorControlLease.queuedPointer` (`:3984`) records the newest pointer
  position this lease handed to the ordered queue. It lives and dies with the
  lease, like `heldKeys` and `heldEdges`.
- `submitControlEvent` (`:2824`) drops a `move` whose fraction equals it, and
  a `scroll` whose `dx` and `dy` are both zero, before any wire turn is
  reserved. Down/up edges are never dropped: they carry button state, not only
  a position, and they update the recorded position like a move. Keys and text
  are untouched (two identical key downs stay two events; auto-repeat belongs
  to the host).

Ordering, input scope and authorization are unchanged: the same events in the
same order reach the same fence and the same commit checks; only events that
would have written an identical state are not offered to the queue.

## Synthetic evidence

`apps/mobile/modules/appshare-mirror/tests/android-session/` is a new offline
JVM Gradle project. It compiles the production session sources (the same pure
Kotlin as the existing `tests/android` harness, plus `MirrorSession`,
`MirrorHomeBinding`, `MirrorLiveTransport`, the audio wire and the picture
binding) with minimum stand-ins for the Android/Expo-only types in `stubs/`,
then runs the real `MirrorHomeBindingTest` fixture: loopback socket, real
`MirrorSession`, armed control lease.

The new case,
`MirrorHomeBindingTest.repeatedPositionAndEmptyScrollReserveNoWireTurn`
(`apps/mobile/modules/appshare-mirror/android/src/test/java/expo/modules/appsharemirror/MirrorHomeBindingTest.kt`,
after `queuedMotionKeepsTheLatestPositionOnEachSideOfEveryButtonEdge`) feeds
one Main turn of 10 identical moves, 5 identical moves at a new point, an empty
scroll, a down, a repeat move, a real scroll, a move back, an up, and two
identical key taps. It reads the exact wire packets and then requires the
socket to stay quiet.

| Run | Command | Result |
|---|---|---|
| Red, base source | `gradle --offline --project-dir apps/mobile/modules/appshare-mirror/tests/android-session cleanTest test --tests 'expo.modules.appsharemirror.MirrorHomeBindingTest.repeatedPositionAndEmptyScrollReserveNoWireTurn'` | FAILED: `org.json.JSONException: JSONObject["pointer"] not found` - the empty scroll took the turn the down should have had |
| Green, fixed source | same command | PASSED |
| Green, whole session suite | `gradle --offline --project-dir apps/mobile/modules/appshare-mirror/tests/android-session cleanTest test` | BUILD SUCCESSFUL, 24/24 passed |
| Green, existing pure suite | `gradle --offline --project-dir apps/mobile/modules/appshare-mirror/tests/android cleanTest test` | BUILD SUCCESSFUL, 177/177 passed |

Gradle is the cached distribution at
`~/.gradle/wrapper/dists/gradle-9.8.1-bin/*/gradle-9.8.1/bin/gradle`; the build
uses the shared Gradle cache and the worktree's own `build/` directories.

Evidence paths (all preserved):

- `~/orca/tmp/android-mirror-input-latency/red-final.log` - base fails
- `~/orca/tmp/android-mirror-input-latency/green-final.log` - 24/24
- `~/orca/tmp/android-mirror-input-latency/green-suite-lease.log` - 24/24
- `~/orca/tmp/android-mirror-input-latency/pure-suite.log` - 177/177
- `~/orca/tmp/android-mirror-input-latency/MirrorSession.fixed.kt` - the patch source used for the red run and restored afterwards
- `apps/mobile/modules/appshare-mirror/tests/android-session/` - harness, stubs and the test wiring

## Not proven here

- No real-device latency claim. The proof counts wire turns and packet
  identity, never time.
- The drop assumes the absolute-pointer protocol: a move to the held position
  is a no-op. If the Mac's own user moves the physical pointer between
  samples, a dropped duplicate does not reassert it; the next distinct move
  does. The control session already assumes the phone owns the pointer.
- A move skipped at the fence keeps its recorded position; a later duplicate
  of it is dropped. That can leave the Mac's pointer at the older position
  until the next distinct move. It is the same assumption the iOS stroke
  makes, and it is self-correcting.
- The extra Main turn in admission and the press buffer stay, for the reasons
  above.

## Closeout status

Kept for review, no removal. The writer has no closeout permission, and the
worktree is dirty and unpublished by instruction (no push, no deletion). It
holds the fix, the new test, the harness and this receipt.
