# Terminal protected detached execution, v2 (revised plan)

Status: proposal only. Not implemented. Revises
`/Users/AleksandrSlobodanyuk/orca/tmp/a15-detached-plan.md` (v1) to close the
three must-not-implement gaps found by the independent security review
(`/Users/AleksandrSlobodanyuk/orca/tmp/appshare-mobile-070/a15-detached-plan-review.md`):
ring-vs-no-replay, identity granularity, and close-vs-detach.
No code changes in this lane; host behavior is design contract, not verified fact
(the Mac host lives in a separate repository).

## 0. What v1 got wrong, in one paragraph each

1. v1 said "no replay" and also specified a 256 KiB output ring, without saying
   whether the ring is ever delivered. Both literal readings are unshippable:
   silent replay of locked-screen output is unconsented disclosure; silent drop
   corrupts the renderer's VT state.
2. v1 said "pairing identity" without pinning it to the exact opener, so a
   second session of the same pairing could win the resume.
3. v1 said "explicit Close kills, unexpected loss retains", but today iOS sends a
   kind-210 `close` on lock/background while Android sends no frame at all, so
   the host cannot tell the two cases apart on either platform.

## 1. Deliberate product change, stated plainly

Retention on unexpected link loss replaces termination as the default for that
path (lock, background, network drop, crash). This is a deliberate change, not
a continuation of the existing default. Termination remains the default for:
explicit Close, retention expiry, any revocation trigger (section 6), cap
refusal (section 5), and host restart. Fail-closed direction is always toward
termination (today's behavior), never toward retention.

Phone lock does NOT destroy retention. A detached job keeps running and
producing output for up to the retention window while the phone is locked.
Resume is blocked until device unlock + app foreground, but the clock keeps
running. UI copy must say this ("Terminal keeps running on the Mac for up to
10 minutes after disconnect"). Explicit statement: a lost or unlocked phone is
equivalent to a live shell for the retention window.

## 2. Output-ring delivery policy (resolves gap 1)

"No replay" in v1 is rescoped into four precise rules; the ring IS delivered,
but only as consented catch-up:

1. **No input replay, ever.** The phone's buffered input queue is dropped at
   detach (already true on suspension). Host-side inbound bytes from the old
   link are discarded and never written to the PTY after resume.
2. **No automatic output replay.** Nothing from the ring is delivered without
   an explicit user tap on "Reconnect to the running Terminal?", followed by a
   granted resume and `opened`. Detach alone delivers zero bytes to anyone.
3. **No cross-identity replay.** Ring contents are bound to the exact opener
   identity (section 3). Any resume request failing the identity check gets no
   output, and the ring is destroyed (not retained for a later guess) on
   revocation or expiry.
4. **Consented catch-up.** After a granted resume, the host streams the ring
   contents as ordinary kind-210 output frames on the resumed attachment, in
   order, before live output. Catch-up is therefore the user re-reading their
   own shell output after explicitly asking to, on the same device key, behind
   device unlock. This is the single allowed delivery path.

Resynchronization details:

- Because catch-up replays every retained byte in order, the renderer needs no
  special VT reset; continuity is preserved by construction.
- On overflow the ring drops oldest bytes up to the next `\n` boundary, so a
  truncation never leaves the stream starting mid-line; a mid-escape-sequence
  cut at the drop point is possible and is accepted (same as any live-stream
  split, which the renderer already tolerates).
- The first catch-up frame is preceded by a host-sent gap banner noting output
  was produced while detached (honest copy, not fabricated shell output).
- Terminal queries (DSR/DA-style) issued by the child while detached go
  unanswered; a child blocked waiting for a reply can hang for the whole
  window. Accepted correctness hole, documented, not a leak.
- The ring is the user's own shell output, unfiltered. It is plaintext in host
  memory (see section 5 for swap/core-dump handling).

## 3. Identity granularity (resolves gap 2)

"Pairing identity" is replaced by an exact opener binding. At attach open the
host records a retention key of four fields:

- `attachment`: the exact attachment UUID that opened the PTY.
- `deviceKey`: fingerprint of the exact device key presented in the
  authenticated Hello that opened it (not the pairing/account, not the Mac's
  idea of the device name).
- `pairing`: the pairing record, still required to be trusted and unrevoked.
- `epoch`: a host-boot generation counter (proves no host restart happened;
  kept in memory only, never persisted).

At resume the host compares ALL of the following, and refuses otherwise:

1. Requested `attachment` equals recorded `attachment`.
2. Presenting device-key fingerprint equals recorded `deviceKey`.
3. Pairing record equals recorded `pairing` AND is still trusted and unrevoked.
4. Presented single-use resume generation equals the one live generation AND
   is unconsumed AND belongs to the current epoch.
5. `epoch` equals the current boot epoch (any host restart invalidates
   everything; stale pre-restart generations can never match because the live
   generation table is memory-only).

Explicit non-goals, documented as assumptions: two holders of the SAME device
key are the same principal by definition (device keys are the trust root; a
copied or restored device key is a full pairing compromise, equivalent to live
session theft today, and out of scope). Distinct sessions and distinct devices
have distinct keys and are refused. Re-pair, device-key rotation, or key change
destroys all retained attachments for that pairing immediately (section 6).

Single-use generation state machine: one live generation per retained
attachment, minted by the host only inside a `resume-offered` catalog on a
link authenticated with the recorded device key, consumed atomically by the
first valid resume request (compare-and-consume under the attachment's serial
queue, section 7). Any new offer invalidates the previous generation. A used,
expired, or superseded generation is refused. The resume offer is
per-connection/per-attachment, sent only on links presenting the recorded
device key, never broadcast to all clients of a pairing (no metadata leak of
detached-session existence/UUID to other clients).

## 4. Close vs detach signaling (resolves gap 3)

New explicit `detach` signal is a launch gate: host retention MUST NOT ship
before both mobile platforms send it, because today the signal does not exist
(iOS sends kind-210 `close` on lock/background, `HomeTerminalSession.swift`
close path; Android closes the link with no frame,
`HomeTerminalSession.kt`).

Protocol change (kind 210, new frame or reserved reason byte, e.g. reason 8
`detached`; exact encoding chosen at implementation, strict-parser tested on
both platforms):

- The explicit Close button is the ONLY sender of `close`. Lifecycle paths
  (iOS `willResignActive`, window-resign-key, scene-deactivate; Android
  detach/cleanup/lock/keyguard paths) send `detach` instead of `close`, then
  close the link.
- Host rule table, evaluated per link in frame order:
  - `close` received: kill PTY immediately via existing cleanup, no retention,
    ever. `close` wins over any `detach` seen on the same link.
  - `detach` received: mark detached, start retention (section 7).
  - Link lost with neither frame (crash, network drop, legacy client):
    retain, i.e. treat as detach. Rationale: retention is the safe direction
    for unknown loss (job survives); `close` must be an affirmative signal.
- After terminal state is reached (`closed`), a later `detach` is a no-op;
  after `detached`, a `close` can only arrive on a new link and is refused
  unless it passes the full resume identity check first (explicit close of a
  resumed session works normally after resume).
- If either platform cannot be updated to send `detach`, the feature does not
  ship: retaining on today's iOS `close` would break the Close action, and
  killing on it would break the feature.

## 5. Caps and memory handling

- Per-attachment ring: 256 KiB (one constant).
- Per-pairing cap: 4 retained attachments / 1 MiB total (one constant each).
- Global host cap: 16 retained attachments / 4 MiB total (one constant each).
- Fail-closed policy on cap breach: refuse the new retention and run normal
  termination cleanup on the detaching PTY immediately. Never kill an older
  retained attachment to make room (deterministic, no surprise destruction of
  someone else's session).
- "Destroys the ring" means explicit zeroization (overwrite bytes, then
  release), not dropping a reference; no copies are kept (no duplicate buffers
  for logging/telemetry).
- "Never written to disk": best-effort via `mlock`/wired memory for ring
  pages plus exclusion from crash reports and core dumps. If `mlock` fails or
  the platform cannot guarantee it, the claim is weakened in code comments and
  docs to "not intentionally written; heap pages may still be compressed or
  swapped" rather than shipped as a false guarantee.

## 6. Revocation trigger set ("immediately", defined)

Each of the following synchronously destroys every retained attachment (PTY
via escalating cleanup, ring via zeroization) for the affected pairing,
through a hook in the revocation path itself, not lazily at re-attach:

pairing revoked, session revoked, device key revoked or rotated, user
sign-out, re-pair (new key), Mac identity change. An already-retained PTY does
not survive until expiry under any trigger. Host asleep: nothing runs while
asleep; pending revocations and expirations are enforced synchronously on wake
before any resume is processed. Host process restart or crash: all retention
is gone (memory-only state); children are subject to normal master-close
semantics.

Expiry cleanup escalation (new policy, explicit): SIGHUP/PTY close first,
then SIGTERM, then SIGKILL, each with a short bounded timeout. A child that
ignores SIGHUP does not survive expiry.

## 7. Time and expiry/resume race rules

- Clock: monotonic continuous time only (`CLOCK_MONOTONIC` /
  `mach_continuous_time`). Wall clock is never consulted. Sleep counts toward
  the window; app nap/frozen process cannot extend it.
- Retention window: 10 minutes, one constant, set once at detach. Reconnect
  attempts, offers, traffic, and foreground/background transitions never
  refresh or extend the deadline.
- Expiry is enforced lazily on every operation (any resume request, any offer
  mint, any state access) with a timer as an optimization only. A resume
  request arriving after the deadline gets the ordinary ended/closed frame and
  honest copy, identical to today.
- Exactly-once cleanup: one serial actor/queue owns each attachment's state
  machine (`live` -> `detached` -> exactly one of `resumed | expired |
  revoked | closed`). The terminal transition runs the existing cleanup
  exactly once; concurrent expiry/resume/revocation/close race on the queue
  and exactly one wins. The two-client resume race is settled the same way:
  atomic generation consume, exactly one winner, the loser gets refusal and
  zero output bytes.
- Resume re-attaches the SAME PTY (same PID/process group, no re-exec); the
  command is never started again.

## 8. Mobile contract (both platforms)

- Detach paths send `detach` (section 4); only the Close action sends `close`.
- Detached screen shows honest copy ("result unknown", detached duration); no
  fabricated output.
- Resume offer shown only for the attachment this client still holds, with Mac
  name and detached duration; explicit tap only, never auto-attach.
- Resume reuses the SAME attachment/lease UUID with a fresh generation; no
  buffered keys sent; new input only after grant + `opened`.
- Lock blocks resume until unlock + foreground. Revoked pairing or changed
  Mac identity refuses. Expiry shows today's honest closed copy.
- The five-distinct-UUID invariant (protocol session checks) gets an explicit
  documented resume exception, since resume legitimately reuses the attachment
  UUID.

## 9. Tests required before implementation

Host (separate repo): expiry closes exactly once under races with
resume/revocation/explicit close (injected clock, deterministic scheduler);
lazily-enforced expiry; ring bounded under a fast producer; zeroization on
destroy; no file I/O; N-attachment cap policy deterministic (newest refused);
revocation destroys immediately per trigger (section 6); re-pair destroys;
host restart clears; resume refuses different pairing / device key / session
key / attachment / expired / stale / reused generation / wrong phase /
replayed grant / name-IP guess; two-client race yields exactly one winner
with zero bytes to the loser; no input forwarded while detached; command
never re-executed (same PID/process group/exec count); explicit close never
retains; detach (frame or silent loss) never kills; close-wins on same link;
`detach` strict-parser tests; output policy tests (locked-screen output
catch-up only after consented resume, overflow drops to newline boundary, gap
banner, partial-escape handling, filter interaction); host sleep/wake
(deadline passes during sleep, enforced on wake); host kill; child ignoring
SIGHUP escalated TERM/KILL; monotonic vs wall clock.

Mobile (both platforms): detached paths send `detach`, Close sends `close`;
never auto-attaches; explicit tap required; buffered input never resent; lock
blocks resume until unlock + foreground; no output delivered while locked;
changed Mac identity or revoked pairing refuses; expiry shows honest copy;
strict-parser tests for the new catalog phase/version including the UUID
reuse exception.
