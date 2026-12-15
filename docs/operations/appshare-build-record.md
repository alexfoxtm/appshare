# AppShare build record

Short recovery record for locally produced products. No binaries, keys or
machine configs live in Git; rebuild from the source commits below.

## Android 334 (built 2026-12-13, not installed)

| Field                               | Value                                                                                   |
| ----------------------------------- | --------------------------------------------------------------------------------------- |
| Source commit / tree                | `73b64a23470c6ae7877afd64061e5a4d73501b83` / `0c8c8e660105e2de831f35d7638de4a6e3d6fddd` |
| Dependency lock (pnpm-lock SHA-256) | `c7a78506d81df32ee532be83ae79bab3686e5b62e83cf2795985975bcdb004f8`                      |
| Package / version                   | `dev.appshare.android.debug` / 0.7.0 (versionCode 334), arm64-v8a                       |
| Unsigned APK SHA-256                | `292580f313774b1b93c2042692dd5a53694c04e1c6b6431c4b1a4f36c203436e`                      |
| Signed APK SHA-256                  | `502590a0f6efd4307b9d91786706237f9e5c651071be6cfb0c2fb0163859d0e2`                      |
| Signer certificate SHA-256          | `179ea8d4f15f09f0d591fa2702026f8f85282e6ad19bffaece759de38fa17a88`                      |
| Rollback source (installed 332)     | `1008c6cfd5beb3ce20aabea6560eb2f36aebab4d`                                              |

Rollback notes: no uninstall and no `adb -d` downgrade. The non-destructive path
is a higher-numbered build of the 332 source (`1008c6cf`) with the same bundle
id and signing key; schema version 2 and all storage keys are shared between
`1008c6cf` and `73b64a23` (source-level check).

Deployment: installed on the physical Galaxy (SM-F976U) on 2026-12-14 00:00Z over
332 by Dot, with Alex's exact confirmation. Verified package name, matching
certificate, installed APK SHA-256 `502590a0…`, and the new AppShare process in
the foreground. Data and settings were not reset. AppShare over Tailscale on the
Galaxy is **not** verified end to end.

## Mobile candidate stack (local, not released)

| Field                            | Value                                                                                                                 |
| -------------------------------- | --------------------------------------------------------------------------------------------------------------------- |
| Serial candidate                 | `297182d0` on `t3/candidate-a17`: Fit/Fill `dd977151` -> A16 `e4e1d716` -> input-mode `af9e51d9` -> A17 `c262bcfe`    |
| Intermediate candidates          | `t3/fitfill-candidate` `1fe70ee2`, `t3/candidate-a16` `ea5d2c6d`, `t3/candidate-input` `aabff5db`                     |
| Detached combined Terminal/pinch | `eaaea880` (detached HEAD): A15 chain + pinch `5ef93ec6`; quality `fca406b0` stopped on a real conflict and is absent |
| Claims                           | Local source candidates only - no release claim, and physical behavior is unverified                                  |

## Android 335 (built 2026-12-14, not installed)

| Field                      | Value                                                                                                                |
| -------------------------- | -------------------------------------------------------------------------------------------------------------------- |
| Source commit / tree       | `3345b8b88865197954d448cb78bf4df977352cd5` / `4fb526a2682cff8fcd4fc06e90f5f35cf767c939` (full-agreed-scope assembly) |
| Package / version          | `dev.appshare.android.debug` / 0.7.0 (versionCode 335), arm64-v8a                                                    |
| Unsigned APK SHA-256       | `292580f3`-class receipt in `home-android-335.VEnhR6MM/receipt.json`                                                 |
| Signed APK SHA-256         | `f023dc9c72619b882139fe97930e142cfbbf0043b45b0c66da22e960c7e95fa7`                                                   |
| Signer certificate SHA-256 | `179ea8d4f15f09f0d591fa2702026f8f85282e6ad19bffaece759de38fa17a88`                                                   |
| Allocator                  | 335 recorded (home `android.txt`, readback)                                                                          |

## Terminal foreground preservation (A15) - local candidate

| Field                 | Value                                                                                                                                                                              |
| --------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Integration candidate | `9792edc2` on local branch `t3/a15-integration`                                                                                                                                    |
| Source chain          | `5c69bf71` (prerequisite) + `414baf75`, `58f4925a`, `534bc30c`, `fb6ff7a3` (oldest first), then the RN SAM adaptation                                                              |
| Scope                 | Local source candidate only: source-level and compiled JVM/JS tests, ordinary staging. Not a device and not a release.                                                             |
| Adaptation            | `WindowFocusChangeListener` is a plain Kotlin interface in RN 0.88.1; the lambda was replaced by an equivalent `object :` in a separate reviewed commit (independent review PASS). |
| Unqualified           | Physical Galaxy behavior and the exact release.                                                                                                                                    |

## iOS Podfile.lock approval state

| Lock SHA-256                                                       | Applies to                                                                                                  | Evidence                                                                                                                                                                                                                                                                              |
| ------------------------------------------------------------------ | ----------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `d3571b566277de92d57d08745396121478293d2ff2b219d6ec6a23bd07ca81c2` | heads BEFORE `db78f2de` (the approved lock)                                                                 | owner approval, builds 335-345                                                                                                                                                                                                                                                        |
| `a7202dabbab62a598d6f0b68812496331cfa7764a842098ec17d2330f1d333e6` | heads containing `db78f2de` (the extended @expo/ui patch)                                                   | `pod install --deployment` fails on the approved lock (`M ExpoUI`); `diff -r` of `@expo/ui/ios` between both checkouts is empty (only Android Kotlin + one TS declaration differ); the regenerated lock differs only in the two ExpoUI path lines; deployment passes with `cmp` clean |
| status                                                             | the regenerated hash is **NOT yet owner-approved** - a single approved hash going forward needs re-approval | builds 347/348 used it with the proof above                                                                                                                                                                                                                                           |

## iPhone/iPad

| Field              | Value                                                                        |
| ------------------ | ---------------------------------------------------------------------------- |
| Fast-lane source   | `73b64a23` (keyboard-only: `7e134cde` + `f7e56ea8`-equivalent)               |
| Saved lock SHA-256 | `d3571b566277de92d57d08745396121478293d2ff2b219d6ec6a23bd07ca81c2`           |
| Lock status        | Provisional (resolved on Xcode 27.2; release pin is 27.1) - not yet approved |

## Mac

| Field              | Value                                                                                           |
| ------------------ | ----------------------------------------------------------------------------------------------- |
| Installed build    | 0.7.0 (336), `dev.appshare.mac`                                                                 |
| Retained artifacts | `mac-334.BQhb7wuh`, `mac-336.HmRp8U3W` under `~/Library/Application Support/AppShare/artifacts` |
