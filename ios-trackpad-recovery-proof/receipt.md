# Receipt: portable iOS Trackpad same-revision recovery proof

Status: PASS. opencode-go/subq-savant-1.4-free wrote one offline Swift proof that
drives the real `MirrorSession` from the assigned revision: 17 precondition checks
pass. No device run. Test only: no production file changed, no shared file
changed, no install, no service, no delegation, no push.

Revision under proof: tree `44809037a40bb850a70a7adedd56c678edb729ba` in
`~/orca/workspaces/appshare-07-push`, read with `git archive`/`git show` only.
Its `MirrorSession.swift` is blob `3c546bea72156bfa4c127c32e97f06c27ac121b5`,
which already carries the `pausedTrackpadRevision` fix; the proof is green there
and a mutation check shows it can fail (below). All compiled blob hashes are in
[provenance.log](evidence/provenance.log).

The shared `MirrorTrackpadSuspensionProbe.swift` in the main checkout was not
edited or run. The append-to-`MirrorSession` technique follows the
`ios-trackpad-resume` lane in `t3-61066672-325681ede3ecc142`, used as evidence.

## Deliverable

- Patch: [ios-trackpad-recovery-proof.patch](ios-trackpad-recovery-proof.patch)
  - sha256 `c93859eb51959ed5b909f692ba84dc8242ba9967cb8dea12aeeeaeaba1906b15`
  - adds only `apps/mobile/modules/appshare-mirror/tests/trackpad-recovery/TrackpadRecovery.swift`
    and `.../regression.sh`; `git apply --check` is clean against the 44809037 tree.
- Fixture: [TrackpadRecovery.swift](TrackpadRecovery.swift)
  - sha256 `24633a007e277754ece940ebad8bb273e0da69feaf930cd25b404efbcbc56a01`
  - appended to a disposable compile copy of the real `MirrorSession.swift`, never
    to a checkout, to seed the private link, window list, lease and presentation.
  - stand-ins only for the two macOS-unbuildable types (`AppShareMirrorView`,
    `HomeRouteGate`); everything else is the revision's own source.
- Evidence: [green.log](evidence/green.log), [mutation.log](evidence/mutation.log),
  [provenance.log](evidence/provenance.log)

## Reproduction

```
cd ~/orca/workspaces/appshare-07-push   # or any checkout of 44809037
git apply /path/to/ios-trackpad-recovery-proof.patch
bash apps/mobile/modules/appshare-mirror/tests/trackpad-recovery/regression.sh
```

This lane runs the same proof against the extracted tree in `source/`:

```
cd ~/.t3/worktrees/appshare-t3-fork-1210/t3-c00dbb34-4bd77e062b90bed9/ios-trackpad-recovery-proof
bash regression.sh
```

Output: `PASS same-revision Trackpad recovery on the real MirrorSession`.

## What the proof drives and asserts

One approved full-display lease on the revision's own `MirrorSession`:

1. The lease does not arm before the admission fence and arms after it.
2. `setInputMode(touchpad)` under the armed grant returns `touchpad`.
3. `pauseControlForPictureLoss` disarms input, drops the effective mode to
   Direct Touch, publishes consent `pending`, and keeps `controlRevision`.
4. A stale owner cannot resume; the refused resume hands back no input.
5. The exact owner and grant resume: input is armed, consent is `active`, the
   revision is unchanged, and the effective mode is Trackpad again.
6. A new selection during a later pause is not overridden by recovery.

The proof is real code, not a model: it calls the session's lease, pause,
resume, revision and mode methods. It has no source-text audit and no user or
device data; fixture identifiers are random UUIDs.

## Proof can fail (mutation on a disposable copy)

`build/mutation` is a copy of the 44809037 source with
`let resumeTrackpad = ...` forced to `false` in `refreshInputMode()`. The same
proof then exits nonzero at
`Precondition failed: recovery re-applies the chosen Trackpad`
([mutation.log](evidence/mutation.log)).

## Standalone evidence: preferable, yes

The proof needs private session state, so it must be appended to a disposable
copy of `MirrorSession.swift`. `run-probes.sh` compiles each probe as a separate
main file and cannot express that without a shared runner change (and its
`session_sources` closure still SKIPs on the two missing types). Keeping this as
standalone evidence under `tests/trackpad-recovery/` leaves `run-probes.sh`, the
shared probe and every production file untouched. If it should later become a
discovered probe, that is a separate shared-runner decision.

Not proven here: UIKit delivering the screenshot notification, a real keyframe
redrawing the resumed picture, rendered gestures, or any device behavior.

## Closeout

Not closed out: no closeout permission. Nothing was deleted, no worktree was
removed, and builds live only in this lane's `build/` and system `TMPDIR`. No
devices, network, installs, shared changes, push or delegation were used. The
coordinator owns closeout.
