# AppShare 0.7 Galaxy Network settings / Sign Out acceptance UI, round 2 of 3

Written 2026-12-11 by the implementation sub-agent. Off-device only: no
device, Simulator, input, install, launch, live auth, real sign-out, host or
account access, signing, push, deploy, root checkout or new worktree.

Read in full before this pass: `astra-review.md` and `opus-verify.md` under
`~/orca/tmp/appshare-mobile-070/galaxy-network-settings`.

## Verdict

| Question | Result |
| --- | --- |
| A stopped/backgrounded node is no longer reported as signed out | **FIXED on Android source** - local presence, native failure marker and generation are projected separately from `state`; Apple `stopped` stays honestly unknown [SRC]/[RUN] |
| A queued Android acknowledgement no longer stands in for completion | **FIXED** - native `logout` waits boundedly for its own generation and answers completed/failed/pending; JS correlates the generation [SRC]/[RUN] |
| Local removal failure preserves the account | **FIXED** - consent is cleared only after a completed engine logout; a failure publishes `logout-state` and keeps the account [SRC]/[RUN] |
| iOS claims only what its response guarantees | **YES in JS** - a bare `{ok}` plus an ambiguous stopped status is `pending`, never a sign-out [SRC]/[RUN] |
| Expo module discovery | **FIXED** - `requireOptionalNativeModule("AppShareNetwork")` on every call [SRC] |
| Unsupported API | **Unavailable** - `unsupported-os` maps to the unavailable state [SRC]/[RUN] |
| Double tap / stale refresh | **FIXED in source** - synchronous single-flight ref and read generations [SRC] |
| Saved Macs, environment credentials, drafts | **UNTOUCHED** - no such API is called; the fixture asserts the saved-Mac methods stay at zero [SRC]/[RUN] |
| Real Galaxy acceptance | **UNRESOLVED** - no device may be used; rendering, cutout/rail, native registration and real sign-out are not proven |

## Pins

| Item | Value |
| --- | --- |
| Owned worktree (sole writable) | `/Users/AleksandrSlobodanyuk/orca/workspaces/appshare-fork-lanes-1210/docs-t3-json` |
| Top-level | the worktree root itself (`git -C ... rev-parse --show-toplevel`) |
| Owned branch | `t3/appshare070-galaxy-network-settings` |
| Exact parent | `e91eeeec0d1b4a3ed2b8b3651c743ba75204a99c` (R1 evidence-only commit) |
| R2 product commit | `a95363e0f6797d1909fbc16e35cc993119da56e2` |
| R1 product commit (still unmerged) | `d30ddc3582ca0124cdc764d58ed231a5b038a3cb` |
| Lane base | `7f1b6da81b6c6af2633329fb205386d9ecfb44f2` |
| Preserved refs | `t3/fork-docs-t3-json-1210` = `81996a69`, `t3/appshare070-galaxy-jni-acceptance` = `bf5f241a` |
| Apple / Android flags | unchanged: `expo-module.config.json` stays Apple-only; no app config, registration, package or bundle identity was touched |

Every git command used the explicit form `git -C <absolute path> ...`.

## Disposition of the R1 findings

| Finding | Disposition |
| --- | --- |
| 1. `stopped` is not signed out | Fixed. Android status now projects `accountSaved` (the auto-start consent/local account fact), `canSignOut`, `failure` and `generation` from one published snapshot. JS treats only a native terminal marker (`signed-out`, `remote-revocation-unconfirmed`, `logout-preference`) as signed out, keeps a saved account across `stopped`, keeps `needsLogin` signed out, keeps a failed removal unknown with a native retry, and keeps Apple `stopped` unknown because Apple reports no local-presence fact. |
| 2. Android acknowledgement races the reread | Fixed. `EmbeddedController.logout` queues the engine work, waits boundedly (10 s) for that exact generation, and returns `Removed`, `Failed` or `Pending`. `NetworkRuntime` returns that payload; JS accepts a status as post-logout evidence only when its generation is not older than the reply. |
| 3. Module discovery via `NativeModules` | Fixed. The resolver uses Expo's `requireOptionalNativeModule` per call. |
| 4. Double tap sends two logouts | Fixed. A synchronous `signingOutRef` owns the action before any await; the disabled/busy state follows the render. |
| 5. `logout-state` leaves no retry | Fixed. `canSignOut` is projected; the Sign Out row is offered for a native retry even when the account label is unknown. |
| 6. API < 30 shows a retry loop | Fixed. `unsupported-os` maps to Unavailable, not a failed read. |
| 7. UI/async nits | Fixed in source: focus refresh, older reads discarded by generation, notice cleared by an explicit retry, notice announced and marked as a polite live region. |
| 8. Test/fixture gaps | The settings fixtures now cover saved-account-stopped, completed logout with matching generation, failed removal preserving the account, bare acknowledgement, stale generation and unreadable status; the reachability test now navigates to and back from the Network page. |
| 9. Gate 2 scope | Recorded as the stated scope: this is AppShare Network account sign-out, not a global reset. Saved Macs, unrelated environment credentials and composer drafts are preserved. |
| 10. Receipt accuracy | R1's offline install failure (`ERR_PNPM_NO_OFFLINE_META`) is recorded here; R1's inaccurate stopped wording is corrected by this round's code and this receipt. |

## Contract

- JS still sends exactly `{"op":"status"}` or `{"op":"logout"}`. No `dir`,
  `role`, port, peer, handle or secret is chosen in JavaScript.
- Android `status` additionally reports `accountSaved`, `canSignOut`,
  `failure` and `generation`; `state` remains the node lifecycle only.
- Android `logout` replies `{ok:true, completed:true, generation, state:"stopped",
  failure, remoteRevoked}` after local removal, `{ok:false, error:"logout-state",
  completed:true, generation}` after a failed removal, or `{ok:true,
  pending:true, generation}` when the bounded wait ends first. Pending is an
  unknown outcome, never a success.
- Apple keeps its existing native reply (`{ok}` for logout, projected status).
  Missing facts stay `null` in JS, so an ambiguous Apple status is unknown.
- The page never calls saved-Mac, credential-reset or identity APIs.

## Checks at `a95363e0`

Logs are private under `~/orca/tmp/appshare-mobile-070/galaxy-network-settings/logs`
and each begins with the commit pin.

| Check | Command | Result |
| --- | --- | --- |
| Settings JS tests | `vp test run --project unit src/features/settings` | **2 files, 4 tests passed** (`40-settings-tests-at-a95363e0.log`) |
| Mobile typecheck | `effect-tsgo tsrs --noEmit` in `apps/mobile` | **exit 0**, 0 errors, 24 pre-existing suggestions in unrelated files (`41-typecheck-at-a95363e0.log`) |
| Kotlin JVM suite | `./gradlew cleanTest test --offline --no-daemon` in a private harness over the module's pure-JVM sources | **BUILD SUCCESSFUL**, including `EmbeddedControllerLogoutTest` (completed removal pins its generation, failed removal keeps the account and consent, pending is never a success) (`42-jvm-tests-at-a95363e0.log`) |
| Android module compile | `./gradlew :appshare-network:compileDebugKotlin --offline --no-daemon --rerun-tasks` in a private copy of an existing generated project, module path pointed at this worktree | **BUILD SUCCESSFUL in 20 s**, so `NetworkRuntime.kt` and `EmbeddedNet.kt` compile together (`43-android-compile-at-a95363e0.log`) |

The shared compile slot `~/orca/tmp/twindesk-compile-slot` was acquired with
atomic `mkdir` and released with `rmdir` around the typecheck and the Android
compile.

Dependency note: no install was run in R2. R1's offline install failed with
`ERR_PNPM_NO_OFFLINE_META`, so the JS checks used the existing
`node_modules` from the sibling checkout at the same lockfile. The Android
unit-test task itself was not run: the module requires a Java 21 toolchain
for `Test` tasks and this machine has Java 17/14; the same test class runs in
the JVM harness above.

## Explicit non-claims

- No rendered UI, screenshot, device or Simulator evidence. The Galaxy
  right-rail/cutout, text wrapping, hit testing and accessibility focus are not
  visually verified.
- No native registration, no live account, no live auth and no real sign-out.
- Android remains unregistered by the unchanged Apple-only Expo config.
- The physical Galaxy gate remains **UNRESOLVED**.
