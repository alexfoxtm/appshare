# AppShare

<img src="assets/appshare-logo.svg" width="276" height="78" alt="AppShare logo">

Use a window from your Mac on a Galaxy Fold, iPhone Duo, or iPad Pro. Tap controls directly. The device keyboard opens when a supported text or password field gains focus in a shared window with control enabled. Use the keyboard button in the stream header to type into the focused control when the keyboard does not open automatically. The Passwords unlock field takes characters available with one key or Shift on the Mac’s active layout when its window is shared. AppShare fits a controllable window to the available space as you rotate, fold or change the size of the viewer. The Mac app’s own minimum window size still applies. A trackpad is available in **Session controls**.

After you connect, **Running** shows the Mac’s open apps. Switch to **All Apps** to browse apps in the Mac’s Applications folders. Tap an app marked **Open & share** to start it on the Mac and share its window.

You can take a screenshot of a shared window with the usual device buttons and share it from the screenshot preview.

Swipe over the shared window to scroll its content. A two-finger tap or a long press requests the Mac control’s contextual menu. Pinch to zoom the picture on your device. On Galaxy, drag with two fingers to reveal clipped parts of the picture. Scrolling depends on the controls the Mac app exposes to Accessibility.

In Claude Desktop, drag the vertical edge of the left sidebar horizontally to resize it. Claude must be in front on the unlocked Mac. AppShare moves the visible Mac pointer along the divider; it releases the drag if the window loses focus or someone uses the Mac.

## Using AppShare

1. On the Mac open **AppShare → Pair Device…**. On the Galaxy, iPhone Duo, or iPad choose **Add a Mac… → Scan the code** and scan the QR on the Mac display. You can also tap the Mac in the nearby list and enter its 12-digit code. Once connected, pick an app from **Running** or **All Apps**. During a share, open **Session controls → Choose App** to switch. Pairing authorizes these choices. AppShare checks the selected app’s windows before sharing. The Mac must be awake and unlocked.
2. You can also start a share from the menu-bar panel on the Mac. Select **Share Window…**, choose the receiving device and a window. View and control are on by default. Clear **Click, scroll, and edit text** for a view-only share. **Ready to Share** means capture and Accessibility are available. **View Only** means the Mac can stream, but Accessibility is unavailable for control. Tap a supported editable field in the shared window to open your device keyboard. On Galaxy, text goes into the Mac field as you type or when your keyboard commits a word, depending on the field. Keep the shared window in front on the unlocked Mac. Some Chromium and Electron editors accept only characters available with one key or Shift on the Mac’s keyboard layout. In Claude Desktop, use a fresh prompt and tap its own **Send** when ready. [Desktop editing checks](docs/QUALIFICATION.md#desktop-app-compatibility)
3. For live microphone input, install **AppShare Microphone** and turn on **Use device microphones** in **AppShare Settings → General** on the Mac. If you start from **Share Window…** on the Mac, enable **Use the device’s mic as AppShare Microphone**. Select **AppShare Microphone** in the shared app or enable the temporary default-input option if the app uses the Mac’s default mic. [Microphone setup](mic/README.md)

   On Galaxy, open **Session controls → Settings** and turn on **Use this device as [app]’s microphone**. If Android asks, choose **While using the app**. That same tap enables the microphone for the selected window once permission is granted. If the microphone row offers **Choose App**, select the window again. On iPad, turn on **Share Microphone** and grant microphone access. The device starts capturing when the Mac app opens the input.

   To also hear the shared app, select **Hear App Audio** on Galaxy or **Play Shared App Audio** on iPad. In **Share Window…** on the Mac, the separate playback permission is **Play this app’s sound on the device for voice chat**. Keyboard dictation uses the mobile keyboard’s own microphone feature independently.
4. To type in iTerm2, open **iTerm2 → Settings → General → Magic** on the Mac and turn on **Enable Python API**. Select the iTerm2 window and **Type in this iTerm2 session** in AppShare’s **Share Window…** panel. Allow AppShare to control iTerm2 when macOS asks. If prompted previously, review **System Settings → Privacy & Security → Automation → AppShare** and reopen the share. [iTerm2 settings](https://iterm2.com/documentation-preferences-general.html) · [iTerm2 Automation permission](https://iterm2.com/python-api-auth.html)

   On Galaxy, tap the shared terminal to open the native keyboard. AppShare fits that window above the keyboard and places Tab, Shift+Tab, Ctrl, navigation and symbol keys in a row above it. Swipe sideways on the row to reveal more keys. Supported Macs also offer tmux pane shortcuts. Committed typing and dictation go to the selected terminal. Use **Go** or **Return** to send Return. Clipboard sharing requires separate consent. Use **Stop Sharing** in the Mac menu to end a share.

On iPhone or iPad, touch and hold a paired Mac’s row or tile and choose **Copy Connection Link**.
Open that link from another app or a Shortcuts **Open URLs** action to connect on the local network.
Links can use the copied Mac ID or a saved LAN address, for example
`appshare://connect?address=studio.local`. If another Mac is connected, AppShare asks before switching.

## Switch windows and return to the desktop

Open **Choose App → Running** from the viewer to see available window previews. If the Running list opened automatically, tap **Show Window Previews** to request them. Compatible hosts can show a separate preview for each eligible visible window across the Mac’s displays. Tap a preview to share the window named on the card, or tap an app in the list to see its other windows. Choices without a preview remain available from the list. AppShare requests these snapshots only while the paired viewer has the chooser open.

Use the thumbnails on the viewer to switch windows. The current window has a preview even when it is the only one open. In the viewer’s **Session controls**, choose **Show More Window Previews** to see images of other switchable windows from the same shared app.

For the full Mac desktop, choose **Start Full Desktop Mode…** from the Mac menu. AppShare restarts and allows already-paired devices on the local network to switch between the desktop and windows. Choose **Return to Window Sharing** on the Mac to switch back to individual window grants.

## Close a shared window or quit its app

During a controlled app share on Galaxy, iPhone Duo, or iPad, open **Session controls**.
Choose **Close Window** to close the shared window, or **Quit App…** and confirm to request a
normal quit of that app. Quitting can close every window of the app. macOS can ask you to save
changes, and AppShare exposes the controls of a dialog attached to the shared window. A prompt
on a different window may need to be answered on the Mac.

## Send a file from the Mac

Connect a paired Galaxy, iPhone Duo, or iPad in AppShare. In the Mac menu, choose **Send File…**
and select a file up to 100 MiB. Tap **Accept** on the receiving device. When AppShare finishes
receiving and verifies the file, choose **Save to Files…** on the Apple viewer or select a location
with Android’s system picker. Cancelling the picker on an Apple viewer keeps the verified file
available to save again while the session stays connected.

## Update Galaxy from the Mac

With Galaxy connected to its paired Mac over AppShare Network or the local network, open
**Session controls → Update from your Mac**. AppShare checks for a staged build. Tap **Download**.
The progress card stays visible while you use the app chooser or shared window. After AppShare
verifies the download, tap **Install Update**. Android confirms the install and may ask you to allow this app as an
installation source. The update must match the installed AppShare package and signing certificate
and have a higher Galaxy build number.

To publish a signed APK on the Mac build host, stage it with the product verifier and the Android
SDK build tools. AppShare shows the staged build in **Settings → AppShare Network**.

```sh
python3 scripts/check-product-artifacts.py --apk /path/to/AppShare.apk \
  --aapt2 /path/to/android-sdk/build-tools/37.0.0/aapt2 --stage-galaxy-update
```

## Update iPhone or iPad from the Mac

On the Mac, choose the device in **AppShare Settings → iPhone & iPad** and enable **Install and
refresh AppShare from this Mac**. A cable connection in AppShare links the viewer to the Apple
device selected in Settings. Use **Refresh Now** once to install the viewer with update support
and sign it for that device.

With the viewer connected to the paired Mac, open **Session controls → Update from your Mac**
and choose **Install Update** when a newer staged build is available. The Mac installs it with
the existing developer profile. The device must be reachable by Xcode and have Developer Mode
enabled. AppShare may close during installation.

## Use the Terminal panel

On the Mac, open **AppShare Settings → General** and turn on **Allow Terminal on paired devices**.
Open the Mac or share an app from a paired iPad, iPhone Duo, or Galaxy, then tap **Terminal** in the viewer toolbar.
The shell runs as your Mac user and opens in a full-screen workspace. Terminal supports colored
output, scrollback, interactive programs, and live sizing. With Terminal open, the keyboard goes to the shell.
Swipe the key row above the keyboard for shell symbols, Ctrl‑C, Shift‑Tab, navigation, and F1–F12.
On iPad and iPhone Duo, touch and hold the Terminal keyboard button to switch key layouts. In iPhone Duo’s book pose, AppShare uses Extended Keys to keep the row clear of the hinge.

Touch and hold terminal output to select a word. Drag the handles to select across lines, then use **Copy**, **Copy Line**, or **Select All**. Use **Text Actions** on iPhone and iPad for paste and links. On Galaxy, use **Paste** on the key row or **Links…** in Terminal’s text actions menu. Web links open after you choose them.
Paste sends text from your device’s clipboard only when you choose **Paste**.

**Hide** returns to the shared app or app picker and leaves the shell running on the Mac. With current viewer and signed Mac builds, the Mac keeps detached sessions for up to 30 minutes, including while AppShare is closed. Reconnect to the same paired Mac and tap **Terminal** to resume with recent output. Unlock the Mac before resuming. Restarting macOS ends the session.

Choose **End Terminal…** from Terminal’s text actions menu to end the shell and its running commands. You can also end all shells from the Mac menu with **End Terminal Sessions**. Turning off Terminal access ends all shells, and removing a paired device ends its shells. The next time an authorized device opens Terminal, AppShare starts a fresh shell.

## Use AppShare across networks

Single-window sharing defaults to **Balanced · Retina** on AppShare Network (15 Mbps at 60 fps, up to the source display’s pixel density). A saved away-quality setting takes precedence. When you tap a regular text field on Galaxy, opening the keyboard keeps the shared picture at its current scale and moves the tapped field above the keyboard.

When **Adaptive frame rate for shared apps** is on in the Mac’s Streaming settings, open **Session controls → Full frame rate** to use the full permitted cadence for the current share. Turn it off from the same menu to resume adaptive pacing. A new share starts with adaptive pacing.

Sign in to **AppShare Network** on the Mac and on each viewer using the same Tailscale account. Complete the first sign-in in the system browser. Under a normal personal-tailnet policy, there is no admin-console step, auth key to copy, or standalone VPN app to configure. A managed tailnet can require approval or restrict which connections are allowed.

With the Mac awake and AppShare running, it appears in the viewer’s device list. For the first connection, choose **Pair Device** on the Mac and scan its QR from inside AppShare, or enter the displayed code. Later, the viewer can automatically reconnect to your remembered, already-paired Mac. Only paired devices can select apps. Removing a device from the Mac revokes its access. The network login is remembered independently on each installation. Signing out of AppShare Network changes only that installation’s network node. A different account in the standalone Tailscale app can stay signed in.

## Sign in to a locked Mac

A paired device can connect while the Mac is awake and your account is still signed in behind the Lock Screen. Enable Screen Sharing for your Mac account. On a supported iPad or Galaxy, tap **Open Mac Lock Screen…** to allow a temporary view of the Mac’s main display. The desktop can briefly appear during unlock.

The Mac supplies its current account name. Enter your Mac password in AppShare to authenticate with Apple Screen Sharing. If macOS still shows the Lock Screen, tap its password field to bring up your device’s keyboard. Type your password and press **Return**. **Keyboard** reopens the keyboard if you dismiss it.

At unlock, AppShare removes the Lock Screen view and stops all desktop pictures and input. When both apps support it, the existing Apple Screen Sharing connection stays open while your paired device is in the foreground choosing or using a shared app. This lets macOS finish unlocking and keeps it from treating the transition to **Choose App** as the end of remote use. Stop, backgrounding, disconnecting, or a new Mac lock ends that connection. The Mac menu also offers **End Screen Sharing** while the device is choosing.

Earlier versions offer **Unlock Mac…** for account authentication. They cannot interact with a second Lock Screen prompt. Signing in after logging out or restarting with FileVault is a different operation.

macOS may restore the Mac’s previous locked state when the final Screen Sharing connection ends. An administrator who wants the usual local idle, sleep and manual lock rules to govern after a remote unlock can turn off `RestoreMachineState` in the system’s `com.apple.RemoteManagement` preferences. This choice applies to all Screen Sharing clients. [Screen Sharing state restoration](https://help.edovia.com/en/screens-5/troubleshooting/log-in-twice-mac/)

If AppShare cannot verify the Screen Sharing connection, open the signed copy in **Applications**. In **AppShare Settings → General**, turn on **Verify screen sign-in in the background**. Approve AppShare in **System Settings → General → Login Items & Extensions** when prompted. The helper checks both ends of AppShare’s own local connection and returns a yes or no. You can turn it off in AppShare Settings.

## Source and builds

Build the Mac host, Galaxy APK, or iPad simulator app with the matching command. Each prints the resulting app path.

```sh
./scripts/build-mac-app.sh
./scripts/build-galaxy.sh
./scripts/build-ipad.sh simulator
```

AppShare displays the Sill release version from `VERSION` followed by the platform's build number, for example `0.6.2 (43)`. Look in Mac Settings → General or at the bottom of the phone or tablet’s Mac chooser. The package builders reserve a higher number for every new Mac, iPad, or Android build. An existing package keeps its number when reinstalled or re-signed.

On the Mac build host, the counters are shared across worktrees in `~/Library/Application Support/AppShare/build-versions`. Keep that directory when moving the build host. Use `APPSHARE_BUILD_STATE_DIR` to point package tooling and CI at an explicitly managed counter directory. If you import a higher-numbered build from elsewhere, reserve above that floor with `scripts/next-build-number.py <platform> --after <build>` (run with `python3`). Skipped numbers are expected when a build fails after reserving one.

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
staging command above and compare the `sha256` in the staged `update.json` with this digest.

Use `./scripts/deploy-mac-app.sh` to build, verify, install to `/Applications/AppShare.app`, and
reopen AppShare. Pass the path to a staged app to verify and install that build.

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

Confirm the install by the install-path UUID changing. The version string stays the same across these rebuilds.

[Design system](design/README.md) · [Shared tokens](design/tokens.json) · [Screen structure](design/surfaces.json) · [Qualification and device tests](docs/QUALIFICATION.md) · [Developer source tracking and notices](UPSTREAMS.md)
