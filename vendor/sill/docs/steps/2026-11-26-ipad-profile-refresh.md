**Settings › iPhone & iPad: keep AppShare on an iPad from this Mac (2026-11-26, branch `t3/ipad-profile-refresh` from main at c26f8f0).**

What: AppShare.app signs and installs the iPad app with the developer certificate (team 5H4D7574Z4,
certificate 86RNYWFF97, identity 80F731EE…3FD2), and renews the free team's 7-day profile before it runs
out, from a new Settings tab. There is no Apple ID mode.

- The stored build. `scripts/stage-ipad-app.sh` builds the unsigned `dev.appshare.ipad` from
  `git archive HEAD` into `~/Library/Application Support/AppShare/ios-developer/AppShare.ipa` and its
  stamp (inputs hash, head, sha256, version, build, Xcode, Go, time), only when those inputs change; the IPA
  first, then the stamp, each by a rename, under a lock; a failed build keeps the stored one. The
  deploy runs it before it replaces the installed app and stops when it fails. AppShare.app never
  carries the iPad app. `Tests/checks/ipad-stage` fails when Sill.xcodeproj or the package products
  it links gain an input the list does not cover.
- The page. Devices from `devicectl` when the page opens or on Scan (never polled); "Install and
  refresh AppShare from this Mac" (off by default); "Refresh automatically" (on once a device is
  switched on); Refresh Now; the rules in words; the stored build and when it was stored; the
  profile's expiry and source; the next automatic refresh; the last result; Sign in to Xcode,
  Install Xcode and "No stored iPad build yet; deploy AppShare to store one".
- The refresh (`Sources/IPadRefresh`). A cached profile is AppShare's only with the exact
  application identifier `5H4D7574Z4.dev.appshare.ipad` (never a wildcard or TwinDesk's). The device
  must be listed with Developer Mode on before anything renews. Refresh Now always renews first; the
  automatic run renews only when the profile is due or missing. A renewal runs only with Xcode
  signed in to the team and the pinned identity present, after restoring any interrupted backup; it moves AppShare's exact-app-ID profiles aside under a manifest, runs
  `xcodebuild -allowProvisioningUpdates` (never `-allowProvisioningDeviceRegistration`) on a one-target
  stub project, then requires the identity set unchanged and a new profile with the device and the
  pinned certificate, or puts everything back. Signing: the pinned identity, the three entitlements,
  verified against the pinned requirement, never ad hoc. Install: `devicectl`, one retry on a
  CoreDeviceError, then "Unlock the iPad, then Refresh now" when it is locked; never uninstall. A
  receipt records what was installed as soon as the device confirms it, before the inventory check.
- The schedule. Armed from the install receipt, else from the cached profiles; due 3 days before the
  expiry; a failed attempt holds the next one 6 h, persisted; a profile renewed but not installed
  never moves the due time later (the floor). An automatic run never adds the app to a device that
  does not have it, and needs a stored build. One one-shot timer, re-evaluated at launch, on wake and
  when the ios-developer folder changes; one run at a time across the app and the CLI.

Verified (scratch folders only; nothing renewed, installed or moved): `Tests/checks/ipad-refresh`
(208 checks, 32 mutants caught after Fable gate 1: the whole attempt path runs against faked ditto,
codesign and devicectl) and `Tests/checks/ipad-stage` (53); the stub project written by `stub-project`
listed by `xcodebuild -list` and built unsigned (`CODE_SIGNING_ALLOWED=NO`, no provisioning); a real stage run into a scratch
folder and a second that skipped; `sign-copy` of that build passing the pinned requirement with
exactly the three entitlements; `status` and `configure` against the real profiles read-only (armed
from cached profiles, due 3 days before). Untested for Noah: a real renewal, a real install and the
automatic run on a device; they run after merge, by the coordinator.
