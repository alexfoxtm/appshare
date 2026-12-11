# AppShare 0.7 Galaxy Network settings / Sign Out acceptance UI, round 1 of 3

Written 2026-12-11 by the implementation sub-agent. Off-device only: no device,
emulator, install, launch, adb input, camera, live auth, real sign-out, network
call, native registration, signing or push. Logs stay outside the repo under
`~/orca/tmp/appshare-mobile-070/galaxy-network-settings`.

Evidence labels: **[SRC]** read in source at the named commit, **[RUN]** produced
by a command in this pass, **[REC]** stated in an existing receipt,
**[UNVERIFIED]** not checked.

## Verdict

| Question | Result |
| --- | --- |
| AppShare Network settings row, page and Sign Out control exist and are reachable | **YES, off-device** - row in Settings, Stack route, visible Sign Out only while signed in [SRC]/[RUN] |
| Native module/API gated, never assumed | **YES** - resolved on every call; absent module reports unavailable [SRC]/[RUN] |
| Android shows an honest unavailable/guest state | **YES** - the module is still unregistered on Android, so the page says it is not enabled yet; no account is invented [SRC] |
| Only canonical `status`/`logout` ops cross JS | **YES** - requests are exactly `{"op":"status"}` and `{"op":"logout"}`; no dir, role, peer, handle or secret [SRC]/[RUN] |
| Sign-out claimed only from authoritative state | **YES** - a logout acknowledgement is always followed by a `status` reread; the page claims sign-out only when that state says so [SRC]/[RUN] |
| Saved Mac list preserved | **YES** - no pairing/forget/reset API is reachable from this page; asserted by the fixture [RUN] |
| Real Galaxy acceptance | **UNRESOLVED** - no device may be used; the physical right-rail/cutout, real native registration and a real sign-out are not proven |

## Pins and provenance

| Item | Value |
| --- | --- |
| Owned worktree (sole writable) | `/Users/AleksandrSlobodanyuk/orca/workspaces/appshare-fork-lanes-1210/docs-t3-json` |
| Top-level | the worktree root itself (`git -C ... rev-parse --show-toplevel`) |
| Common git dir | `/Users/AleksandrSlobodanyuk/orca/workspaces/appshare-t3-fork-1210/.git/worktrees/docs-t3-json` |
| Preserved docs branch | `t3/fork-docs-t3-json-1210` = `81996a6987b00eee67a854f0735ecdc398a418b0` |
| Preserved evidence branch | `t3/appshare070-galaxy-jni-acceptance` = `bf5f241a13011a4ed177fb6f02bd171a79c2bb13` |
| Lane base | `7f1b6da81b6c6af2633329fb205386d9ecfb44f2` (merge of `e81026d9` into `t3/appshare-mobile-fork-1210`) |
| Owned branch | `t3/appshare070-galaxy-network-settings` |
| Code commit | `d30ddc3582ca0124cdc764d58ed231a5b038a3cb` |

Every git command used the explicit form `git -C <absolute path> ...`. No new
worktree was created and the integration branch was not written.

The round-1 JNI/product receipt was read from the evidence branch:
`test-evidence/appshare070-galaxy-jni-acceptance/receipt.md` at `bf5f241a`.
Its point 2 ("Sign Out clearance") records that at `7f1b6da8` no Sign Out
control existed anywhere under `apps/mobile/src`, and that the closest action
was Remove environment. This pass adds the missing settings surface; it does
not replace that removal flow.

## Changed files

All in the settings/Stack area, no shared package, connection runtime,
onboarding or native file:

- `apps/mobile/src/features/settings/appshare-network/appshareNetworkManagement.ts` - typed management consumer.
- `apps/mobile/src/features/settings/appshare-network/useAppShareNetworkManagement.ts` - resolves the optional native module per call.
- `apps/mobile/src/features/settings/appshare-network/SettingsAppShareNetworkRouteScreen.tsx` - the page.
- `apps/mobile/src/features/settings/appshare-network/appshareNetworkLayout.ts` - safe-area padding.
- `apps/mobile/src/features/settings/appshare-network/appshareNetworkManagement.test.ts` - one normal and one failure fixture.
- `apps/mobile/src/features/settings/SettingsAppearanceRouteScreen.tsx` - the AppShare Network row.
- `apps/mobile/src/features/settings/components/settings-page-targets.ts` - the new page target.
- `apps/mobile/src/Stack.tsx` - `SettingsAppShareNetwork` route.

Appearance sections, the open-source licenses row and the Mirror route's
gesture options are untouched.

## Native contract used

The page only reaches `NativeModules.AppShareNetwork.call`, with a request
typed as `{op: "status"}` or `{op: "logout"}`. The native module owns the state
directory and role: Android `NetworkCallPolicy` allowlists the five management
ops and `NetworkRuntime` builds the canonical logout request; iOS
`NetworkEngine.manage` does the same with `dir`/`role` injected natively. A
caller-supplied `dir`/`role` is never sent from this UI.

Reply fields are parsed through a small allowlist (`ok`, `error`, `state`,
`account`, `name`) and bounded before display. No backend text, peer token,
port, handle or key can reach the page.

`createAppShareNetworkManagement(resolveNative)` takes a resolver, not a
captured module, so the current service is used on each call. After a
successful logout acknowledgement it calls `status` again and returns
`signed-out` only when the reread state is `stopped`/`needsLogin` without an
account; an unreadable or still-signed-in reread returns `not-signed-out` or
`failed`, and the page shows that honestly. Pairing state is never touched, so
the saved Mac list survives.

## Gating and honest states

- Module absent or `call` not a function: **Unavailable**. On Android the copy
  says AppShare Network is not enabled on Android yet; elsewhere it says it is
  not available in this build. No account, no Sign Out.
- Status read failed or malformed: **Couldn't read the account**, with a Retry
  button. Nothing is claimed to have changed.
- `running`/`needsApproval`, or a known account in an error state: **Signed in**
  and the Sign Out row is visible with a button role, label, hint, busy and
  disabled state.
- `stopped`/`needsLogin` without an account: **Not signed in** (guest), no Sign
  Out.
- Anything else: **Account state unknown**, no success claim.

## Layout

`appShareNetworkContentPadding` returns per-side padding: bottom
`max(inset, 18) + 18`, left and right `max(inset, 20)`. The right inset is kept
separately so the Galaxy cover's rounded edge and camera rail are respected
rather than folded into one horizontal value. The fixture checks the floor and
that a larger right inset wins.

## Checks run

Shared compile slot `~/orca/tmp/twindesk-compile-slot` was acquired with atomic
`mkdir` and released with `rmdir` around the typecheck.

| Check | Command | Result |
| --- | --- | --- |
| Mobile typecheck | `effect-tsgo tsrs --noEmit` in `apps/mobile` | **exit 0** - 0 errors, 24 pre-existing suggestions (TS377141 in unrelated files) |
| Settings unit tests | `vp test run --project unit src/features/settings` | **2 files, 3 tests passed** |

The normal fixture drives a fake native module with a running account, a
logout acknowledgement and a stopped reread: requests are exactly
`status`, `logout`, `status`; the result is `signed-out`; saved-Mac methods are
never called; the settings target and right-inset padding are asserted. The
failure fixture covers an absent module (unavailable, no account) and a
malformed status with an acknowledged logout (failed, never a sign-out claim).

## Explicit non-claims

- No rendered UI evidence, screenshot or device run: the fixtures are
  logic-level with a fake native module.
- No native registration: `expo-module.config.json` is still Apple-only, so
  Android remains unavailable by construction.
- No live auth, no real account, no real sign-out was performed.
- No network or host was opened; no install, camera, signing or push.
- The real Galaxy gate stays **UNRESOLVED**: physical layout on the cover
  display, runtime module registration, engine behaviour and a real sign-out
  still need a device pass that this lane may not perform.
