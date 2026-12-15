# Build and install AppShare

[Back to the project](../README.md) · [User guide](USAGE.md)

Run the commands below from the repository root. The signed package workflow uses the maintainer’s configured Apple Development identity. See the platform requirements and signing details before building on another machine.


Build the Mac host, Galaxy APK, or iPad simulator app with the matching command. Each prints the resulting app path.

```sh
./scripts/build-mac-app.sh
./scripts/build-galaxy.sh
./scripts/build-ipad.sh simulator
```

These commands are the **native Sill-based** lanes. The Galaxy example is a
Debug APK, not the unsigned AppShare Home Release. For Expo Home on iPhone,
iPad, or Galaxy, use the separate AppShare mobile repository and its
`docs/operations/appshare-mobile.md`. Do not use a Debug APK for release
verification or in-place update.

Mac and iPad build entry points publish the verified app, available dSYMs,
build logs and a bundle digest receipt under
`~/Library/Application Support/AppShare/artifacts`. Use
`APPSHARE_ARTIFACTS_DIR` for a different absolute path outside Orca scratch.
The receipt records the locally observed Git commit and whether its checkout
was dirty; a dirty build does not establish the source tree used for release.
In-progress compiler data is isolated in a new temporary directory and is
removed after publication or failure. Keep signed releases and previous
deployments separate from reusable dependencies.

AppShare displays the Sill release version from `VERSION` followed by the platform's build number, for example `0.6.2 (43)`. Look in Mac Settings → General or at the bottom of the phone or tablet’s Mac chooser. The package builders reserve a higher number for every new Mac, iPad, or Android build. An existing package keeps its number when reinstalled or re-signed.

On the Mac build host, the counters are shared across worktrees in `~/Library/Application Support/AppShare/build-versions`. Keep that directory when moving the build host. Use `APPSHARE_BUILD_STATE_DIR` to point package tooling and CI at an explicitly managed counter directory. If you import a higher-numbered build from elsewhere, reserve above that floor with `scripts/next-build-number.py <platform> --after <build>` (run with `python3`). Skipped numbers are expected when a build fails after reserving one. An explicit
`APPSHARE_BUILD_NUMBER` is a previously coordinated release override: it bypasses
both allocation and `--after`. Clear it before reserving or importing a floor.
Record separate packaged and installed evidence for each device; matching
numbers alone do not prove that all platforms accepted the build.

Mac builds require the Apple Development identity ending in `(86RNYWFF97)` on team
`5H4D7574Z4`. The default certificate fingerprint is `80F731EE19E02914C4634D57E8F7B1ADDDD63FD2`.
To select a replacement certificate for the same signing identity, set
`APPSHARE_MAC_SIGN_IDENTITY=<40-hex-fingerprint>` for both the build and the deploy.
Keep the certificate's common name when renewing to preserve the app's designated requirement.

For a matching Mac and Galaxy release, build the signed Galaxy APK from the same reviewed
commit and check that its certificate matches the installed Galaxy update lineage. Set `apk`
to the signed APK path, `android_build` to its reserved Galaxy build number, and `aapt2` to
the SDK build-tools binary next to `apksigner`.

```sh
app="$(APPSHARE_GALAXY_APK="$apk" APPSHARE_GALAXY_BUILD="$android_build" \
  APPSHARE_AAPT2="$aapt2" ./scripts/build-mac-app.sh)"
./scripts/check-mac-signature.sh "$app"
python3 scripts/check-product-artifacts.py --mac "$app" --apk "$apk" \
  --android-build "$android_build" --aapt2 "$aapt2" --verify-bundled-galaxy-apk
```

The optional APK is sealed in `Contents/Resources/Galaxy/AppShare.apk`. The verifier prints
its matching SHA-256. To publish the update, pass the sealed APK to the separate Galaxy
[Galaxy update staging command](USAGE.md#update-galaxy-from-the-mac) and compare the `sha256` in the staged `update.json` with this digest.

Use `./scripts/deploy-mac-app.sh` to build, verify, install to `/Applications/AppShare.app`, and
reopen AppShare. Pass the path to a staged app to verify and install that build.
Use `--host-only` to leave the mobile staging area untouched. Graceful quit is
the default; `--force-quit` explicitly enables forced termination. On upgrade
the previous bundle is retained as a verified copy before the installed app is
replaced, but that does not establish its signing validity. If retaining it
fails, the deploy stops with the installed app unchanged.

The deploy also stores the unsigned iPad app outside AppShare.app, in `~/Library/Application Support/AppShare/ios-developer`, with `./scripts/stage-ipad-app.sh` (it rebuilds only when the iOS sources change). **AppShare Settings → iPhone & iPad** signs that build with the developer certificate, installs it on the device you choose, and refreshes its profile automatically when less than 3 days remain (retrying 6 hours after a failed attempt). It needs Xcode signed in to the team. `vendor/sill/docs/BUILD-AND-RUN.md` lists its CLI, `appshare-ipad-refresh`.

Use `./scripts/build-ipad.sh device` for an unsigned hardware build. The network library requires Go 1.27.4. Apple builds require Xcode. The Android build requires JDK 17, SDK platform 36 and NDK 29.0.14206865.

Renew the signed iPad build once a week. The free Personal Team profile for `dev.appshare.ipad` expires after 7 days.

```sh
APPSHARE_IPAD_UDID=<UDID> ./scripts/build-ipad-signed.sh --fresh-profile
```

The script runs `network/build.sh apple`, parks only the cached profiles for this app, and builds Release for `generic/platform=iOS` with automatic signing. After a successful fresh-profile build, the parked old profile is deleted. On failure it is restored. `APPSHARE_IOS_TEAM` overrides the team (the default is `5H4D7574Z4`).

A kill -9 leaves the parked profiles in the backup directory the script prints. `manifest.tsv` there has the original path, a tab, and the parked path. Put them back with:

```sh
while IFS=$'\t' read -r src dest; do mkdir -p "$(dirname "$src")" && mv -f "$dest" "$src"; done < <backup>/manifest.tsv
```

Install is a separate step. If the first attempt reports CoreDeviceError 4000, run the same install command once more:

```sh
xcrun devicectl device install app --device <UDID> <app>
```

Confirm the install by checking application identifier, build number and install path. Reinstalling a checkpoint or renewing the existing product profile does not itself verify backend or device behavior.

[Design system](../design/README.md) · [Shared tokens](../design/tokens.json) · [Screen structure](../design/surfaces.json) · [Qualification and device tests](QUALIFICATION.md) · [Developer source tracking and notices](../UPSTREAMS.md)
