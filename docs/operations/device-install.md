# Device install / read-back / rollback runbook

Four real devices. One rule: **no install without a confirmed non-destructive
rollback.** This runbook gives commands plus expected output. Anything this
checkout cannot source is marked **UNVERIFIED** — confirm it at the console
before you touch a device.

Sourced in this checkout (verified 2026-12-14 at `297182d0`):

- `scripts/appshare-home-release.sh` — unsigned local builds only. It never
  installs, signs, pushes, or launches EAS (see header comment and
  `docs/operations/appshare-mobile.md`).
- `scripts/appshare-home-export.sh` — private disposable export of the exact
  reviewed commit.
- `scripts/appshare-home-package-input.py` — stamps the reserved build number;
  Android IDs `dev.appshare.android.debug`, iOS IDs `dev.appshare.ipad`.
- `scripts/appshare-home-receipt.py` — verifies the unsigned product:
  Android package/version/ABI-bytes, iOS bundle/build/Home flags, unsigned
  state on both.
- `docs/operations/appshare-mobile.md` — the unsigned-build procedure this
  runbook assumes already passed.

NOT in this checkout (names come from the lane brief / prior receipts;
re-verify before use):

- `scripts/build-mac-app.sh`, `scripts/deploy-mac-app.sh` (incl.
  `--host-only`) — **no such files exist in this checkout** (checked by glob
  and grep). The Mac host repository lane owns these paths and flags.
- `scripts/next-build-number.py` — referenced by `appshare-mobile.md` as
  living in the **Mac host repository**, not here.
- Build numbers 332 / 334 / 335, the iOS profile expiry of Dec 17, and the
  "approved-lock Home route" label — prior-receipt claims, not verifiable
  from this checkout. Re-confirm each at install time (commands below).
- `adb`, `devicectl`, `xcodebuild`, `aapt2` invocations below are standard
  platform tools, not repo wrappers. Expected outputs are given so you can
  tell pass from fail.

## 0. Safety gates — before ANY install, on ANY device

Do these in order. Any failure stops the install.

### 0.1 Device identity match

Confirm you are talking to the intended physical device, not a neighbour on
the same host.

```sh
# Android (Galaxy): exactly one device, note the serial.
adb devices -l
# Expected: one `device` line whose serial matches the Galaxy bench tag.
```

```sh
# iOS (iPhone Duo / MJ iPad): list locally reachable devices.
xcrun devicectl list devices
# Expected: the target device present with its UDID; match the UDID against
# the bench tag before proceeding.
```

```sh
# Mac: confirm host identity.
hostname && sw_vers -productVersion
# Expected: the bench Mac's hostname and a macOS version you recognise.
```

Confirmation needed: operator states the serial/UDID/hostname match **aloud
or in the install log** before continuing.

### 0.2 Package / signer match

The candidate must carry the production Home identity, never a dev/preview
variant:

| Device | Expected identity |
| --- | --- |
| Mac | the Mac host lane's bundle identity (confirm from the host repo lane) |
| iPhone Duo / MJ iPad | `dev.appshare.ipad` |
| Galaxy | `dev.appshare.android.debug` (suffix intentional for Home Release) |

Sourced checks (run against the staged artifact, before install):

```sh
# Android: manifest identity + reserved version.
aapt2 dump badging "$ARTIFACT/AppShare.apk" | head -3
# Expected first line:
# package: name='dev.appshare.android.debug' versionCode='<RESERVED>' ...
```

```sh
# iOS unsigned tree: the receipt script enforces bundle + build + flags.
/usr/bin/python3 scripts/appshare-home-receipt.py ios "$REV" "$TREE" "$NUMBER" "$LOCK" "$ARTIFACT" "$ENGINE"
# Expected: exit 0 and JSON with "stage":"unsigned-local-build-output-not-device-accepted".
```

For **signed** artifacts (the actual install candidates), signer match is
verified at install time — see per-device sections. If the signer on the
candidate differs from the signer of the currently installed build, **stop**:
that is a reinstall path, not an upgrade.

### 0.3 Confirmed non-destructive rollback

Before installing, you must hold ALL of:

1. The exact currently-installed build's artifact (or its build number +
   receipt JSON) retained in `APPSHARE_ARTIFACTS_DIR` (outside Orca
   scratch — the release script refuses scratch paths).
2. A rollback candidate with a **higher** build number built from a known
   source (mobile upgrades reject downgrades; see 0.4).
3. Read-back commands rehearsed (sections 1–3) so you can prove what is on
   the device before and after.

Confirmation needed: operator records `current build = N (receipt sha …)`,
`rollback candidate = M > N (receipt sha …)`, artifact paths, in the install
log.

### 0.4 No downgrade, no uninstall

- Never `adb uninstall`, never delete the iOS app, never drag the Mac app
  to Trash as a "clean install". Uninstall destroys local data and the
  rollback chain.
- Never `adb install -d` (downgrade flag) and never install a build number
  ≤ the installed build. If the candidate's number is not higher, stop and
  reserve a new number (`ipad` counter for iPhone/iPad, `android` counter
  for Galaxy, per `appshare-mobile.md`).
- iOS: never install past a provisioning-profile expiry without a fresh
  profile. Prior receipt says the current profile expires **Dec 17** —
  **UNVERIFIED here**; check `embedded.mobileprovision` → `ExpirationDate`
  on the candidate before installing (section 2).

---

## 1. Mac (`dev.appshare.mac`)

> **UNVERIFIED route.** `scripts/build-mac-app.sh` and
> `scripts/deploy-mac-app.sh --host-only` are named by the lane brief but do
> not exist in this checkout. Do not run them from memory. The Mac host
> repository lane must confirm exact paths, flags, and artifact locations
> first. What follows is the procedure skeleton with sourced principles.

### 1.1 Build / deploy route (to confirm with the host lane)

Lane-brief route (confirm before use):

```sh
# UNVERIFIED — confirm path and flags with the Mac host repo lane first.
./scripts/build-mac-app.sh        # produces the Mac artifact
./scripts/deploy-mac-app.sh --host-only   # host-only deploy, no relay push
```

Gates that apply regardless of exact flags:

- Build from the exact reviewed commit (same `rev-parse {commit}` / tree
  discipline as `appshare-home-export.sh`).
- Artifacts land under the AppShare artifacts directory in Application
  Support (the `APPSHARE_ARTIFACTS_DIR` convention), never in Orca scratch.
- `--host-only` (or its confirmed equivalent) is mandatory: the deploy must
  not push, publish, or touch the relay.

### 1.2 Artifacts retention

Retain per Mac build, next to the mobile artifacts:

- The packaged app (or installer/dmg) as deployed.
- Its receipt: source commit, tree, build number, lock sha, package sha256
  (mirror the `appshare-home-receipt.py` JSON fields).
- The previous known-good packaged app + receipt (the rollback).

### 1.3 Read back the installed build

```sh
# UNVERIFIED exact plist path — confirm against the host lane's bundle ID.
defaults read /Applications/AppShare.app/Contents/Info.plist CFBundleVersion
md5 -q /Applications/AppShare.app/Contents/MacOS/AppShare  # or shasum -a 256
# Expected: the installed build number matches the install log; hash matches
# the retained artifact.
```

If the host lane gives a different install path or binary name, use theirs
and record it in the install log.

### 1.4 Rollback (retained artifacts + rollback candidate)

1. Re-run the confirmed host-only deploy with the **retained previous**
   packaged app (or the higher-numbered rollback candidate from 0.3 — never
   a lower number than what is currently installed if the platform rejects
   downgrades).
2. Re-run the read-back (1.3); build number and hash must match the
   retained artifact.
3. If neither the retained previous nor a forward build restores the Mac,
   stop and escalate — do not improvise flags.

---

## 2. iPhone Duo / MJ iPad (`dev.appshare.ipad`)

Sourced identity: `dev.appshare.ipad`, `CFBundleVersion` = reserved build,
Home flags `AppShareHomePairingEnabled`, `AppSharePairingEnabled`,
`AppShareMirrorLiveEnabled` — all enforced by
`scripts/appshare-home-package-input.py` (ios) and
`scripts/appshare-home-receipt.py` (ios).

### 2.1 Approved-lock Home route (UNVERIFIED label)

The lane brief calls this the "approved-lock Home route": signed archive +
development IPA installed via `devicectl`/Xcode. The signing step itself is
**not** in this checkout (the release script builds with
`CODE_SIGNING_ALLOWED=NO`). Confirm the signer, profile, and IPA path with
the signing lane before installing.

### 2.2 Signed archive + development IPA (confirm with signing lane)

```sh
# Operator confirms, and logs, before install:
#   - IPA path and sha256
#   - signing identity (must match the installed build's signer)
#   - embedded.mobileprovision ExpirationDate (prior receipt says Dec 17 —
#     UNVERIFIED here; read it from the candidate, do not trust memory):
/usr/bin/security cms -D -i /path/to/embedded.mobileprovision | plutil -p - | grep -i -A1 expiration
```

### 2.3 Install via devicectl / Xcode

```sh
xcrun devicectl device install app --device <UDID> /path/to/AppShare.ipa
# Expected: install completes with success status; no error about signer
# mismatch or expired profile.
```

Xcode Organizer install is the accepted alternative; the same signer/profile
gates apply. Match `<UDID>` against the 0.1 listing.

### 2.4 Build read-back

```sh
# Installed build number and identity (bundle id must read dev.appshare.ipad).
xcrun devicectl device info apps --device <UDID> 2>/dev/null | grep -i -A3 appshare
# UNVERIFIED exact subcommand output shape — if devicectl does not report
# per-app versions on this Xcode, read back via Xcode Organizer → device →
# installed apps, or the app's in-app settings/about screen, and log which
# method was used.
```

Minimum bar: record the read-back method + observed build number in the
install log, and confirm it equals the intended candidate.

### 2.5 Rollback (previous installed signed build; profile expiry Dec 17)

1. Keep the previously installed signed IPA + its receipt (build number,
   sha256, profile expiry) — that is the rollback.
2. Rollback = install the retained previous signed IPA via the same
   devicectl command (2.3). Never delete the app first.
3. **Profile expiry (Dec 17, UNVERIFIED):** if today is past the installed
   build's profile `ExpirationDate`, the old build may stop launching and a
   same-build reinstall will not save you — the rollback must then be a
   **freshly signed forward build** (higher build number, valid profile).
   Check the date before you need it.

---

## 3. Galaxy (`dev.appshare.android.debug`)

Sourced identity: `dev.appshare.android.debug`, `versionCode` = reserved
build, arm64-only ABI set with byte-identical `libappshare_net.so` —
enforced by `scripts/appshare-home-release.sh` (android) +
`scripts/appshare-home-receipt.py` (android).

### 3.1 The signed APK (confirm with signing lane)

The release script stages an **unsigned** APK (`APK Sig Block 42` absent,
no `META-INF/*.SF|RSA|DSA|EC` — receipt-enforced). The install candidate is
the separately **signed** APK. Before installing, confirm and log:

```sh
aapt2 dump badging /path/to/signed.apk | head -3
# Expected: package: name='dev.appshare.android.debug' versionCode='<RESERVED-higher-than-installed>' ...
```

### 3.2 Install: `adb install -r` (upgrade path, keeps data)

```sh
# -r = reinstall keeping data. Never uninstall first; never add -d.
adb install -r /path/to/signed.apk
# Expected: `Success`. Any FAILURE_* stops the install — log it verbatim.
```

`adb install -r` fails on signer mismatch or downgrade by design. Treat such
a failure as the gate working, not as a reason to force flags.

### 3.3 Build read-back via dumpsys

```sh
adb shell dumpsys package dev.appshare.android.debug | grep -E "versionCode|versionName|codePath"
# Expected: versionCode=<installed build>, package name matches, codePath sane.
```

Record the observed `versionCode` in the install log and confirm it equals
the candidate.

### 3.4 Rollback: no uninstall, no `adb -d` — a higher-numbered build of the 332 source

Rules (no exceptions):

- Never `adb uninstall dev.appshare.android.debug`. Never `adb install -d`.
- A rollback that the device accepts is a **forward** install (`adb install
  -r`) of a build numbered **higher** than whatever is currently on the
  device, built from a known-good source.

### 3.5 The 332 / 334 / 335 state (prior receipt, UNVERIFIED here)

Per prior receipts (not verifiable from this checkout — confirm at the
console with 3.3 before acting):

- **332** is claimed as the last known-good source; the rollback
  candidate is a higher-numbered build of the 332 source.
- **334 / 335** are claimed later builds under test, not rollback
  material unless explicitly promoted.

```sh
# Confirm ground truth first — do not trust the table above over the device:
adb shell dumpsys package dev.appshare.android.debug | grep -E "versionCode|versionName"
# Then: rollback candidate versionCode must be > observed versionCode.
aapt2 dump badging /path/to/rollback.apk | head -1
```

---

## 4. Confirmation checklist (each step needs one)

| Step | Who confirms | How |
| --- | --- | --- |
| 0.1 device identity | operator | serial/UDID/hostname in the install log |
| 0.2 package/signer | operator | badging / receipt output pasted in the log |
| 0.3 rollback held | operator | current build + receipt sha, rollback build + receipt sha, artifact paths |
| 0.4 no-downgrade | operator | candidate number > installed number, in writing |
| 1.x Mac install | host lane + operator | exact script paths/flags confirmed; read-back pasted |
| 2.x iOS install | signing lane + operator | IPA sha, signer, profile expiry logged; devicectl success + read-back |
| 3.x Android install | signing lane + operator | APK badging logged; `Success`; dumpsys versionCode logged |

If any cell is empty, the install does not happen. Paste raw command output,
not summaries — the next operator replays from your log.
