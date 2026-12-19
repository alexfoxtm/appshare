# AppShare user guide

[Back to the project](../README.md) · [Build and install](BUILD.md) · [0.7.0 guides](guides/README.md)

Use a window from your Mac on a Galaxy, iPhone, or iPad. Tap controls directly. The device keyboard opens when a supported text or password field gains focus in a shared window with control enabled. Use the keyboard button in the stream header to type into the focused control when the keyboard does not open automatically. The Passwords unlock field takes characters available with one key or Shift on the Mac’s active layout when its window is shared. AppShare fits a controllable window to the available space as you rotate, fold or change the size of the viewer. The Mac app’s own minimum window size still applies. A trackpad is available in **Session controls**.

## What's new in 0.7.0

The [0.7.0 changelog](../CHANGELOG.md) has the full list. Each feature has a guide in [docs/guides](guides/README.md): [Send files](guides/send-files.md) · [Window stills](guides/window-stills.md) · [Terminal paste](guides/terminal-paste.md) · [Select text on iOS](guides/select-text-ios.md) · [Zoom and keyframe](guides/zoom-and-keyframe.md) · [Chooser pictures](guides/chooser-pictures.md) · [Recents preview](guides/recents-preview.md) · [Typing on iOS](guides/ios-text-entry.md) · [Picture while opening](guides/picture-while-opening.md) · [Opening hold](guides/opening-hold.md) · [Audio route](guides/audio-route.md) · [Fold zoom](guides/fold-zoom-range.md) · [Capture retry](guides/capture-retry.md) · [Stop Control](guides/stop-control.md) · [VoiceOver names](guides/voiceover-names.md) · [Permission announcement](guides/screen-recording-announcement.md) · [Space overview](guides/space-overview.md).

Desktop switching stays off in 0.7.0. The Space switch stays off too.

After you connect, choose a view from **Tiles** or **List**. In **App Windows**, **Running** shows the Mac’s open apps. Tap one to share its window.

You can take a screenshot of a shared window with the usual device buttons and share it from the screenshot preview.

Swipe over the shared window to scroll its content. A two-finger tap or a long press requests the Mac control’s contextual menu. Pinch to zoom the picture on your device. On Galaxy, drag with two fingers to reveal clipped parts of the picture. Scrolling depends on the controls the Mac app exposes to Accessibility.

In Claude Desktop, drag the vertical edge of the left sidebar horizontally to resize it. Claude must be in front on the unlocked Mac. AppShare moves the visible Mac pointer along the divider; it releases the drag if the window loses focus or someone uses the Mac.

## Using AppShare

1. On the Mac open **AppShare → Pair Device…**. On the Galaxy, iPhone, or iPad choose **Add a Mac… → Scan the code** and scan the QR on the Mac display. You can also tap the Mac in the nearby list and enter its six-digit code. Once connected, choose **Full Screen Mirror**, **App Windows**, or **Terminal**. AppShare checks the selected app’s windows before sharing. The Mac must be awake and unlocked.
2. You can also start a share from the menu-bar panel on the Mac. Select **Share Window…**, choose the receiving device and a window. View and control are on by default. Clear **Click, scroll, and edit text** to share the window without pointer and text control. **Ready to Share** means window capture is available. Tap a supported editable field in the shared window to open your device keyboard. On Galaxy, text goes into the Mac field as you type or when your keyboard commits a word, depending on the field. Keep the shared window in front on the unlocked Mac. Some Chromium and Electron editors accept only characters available with one key or Shift on the Mac’s keyboard layout. In Claude Desktop, use a fresh prompt and tap its own **Send** when ready. [Desktop editing checks](QUALIFICATION.md#desktop-app-compatibility)
3. For live microphone input, install **AppShare Microphone** and select **AppShare Microphone** in the shared app. A paired device may use its microphone with no further Mac setting; pairing is the only permission. If you start from **Share Window…** on the Mac, the panel’s **Use the device’s mic as AppShare Microphone** chooses the mic for that share. [Microphone setup](../mic/README.md)

   On Galaxy, open **Session controls → Settings** and turn on **Use this device as [app]’s microphone**. If Android asks, choose **While using the app**. That same tap enables the microphone for the selected window once permission is granted. If the microphone row offers **Choose App**, select the window again. On iPad, turn on **Share Microphone** and grant microphone access. The device starts capturing when the Mac app opens the input.

   To also hear the shared app, select **Hear App Audio** on Galaxy or **Play Shared App Audio** on iPad. In **Share Window…** on the Mac, the separate playback permission is **Play this app’s sound on the device for voice chat**. Keyboard dictation uses the mobile keyboard’s own microphone feature independently.
4. To type in iTerm2, open **iTerm2 → Settings → General → Magic** on the Mac and turn on **Enable Python API**. Select the iTerm2 window and **Type in this iTerm2 session** in AppShare’s **Share Window…** panel. Allow AppShare to control iTerm2 when macOS asks. If prompted previously, review **System Settings → Privacy & Security → Automation → AppShare** and reopen the share. [iTerm2 settings](https://iterm2.com/documentation-preferences-general.html) · [iTerm2 Automation permission](https://iterm2.com/python-api-auth.html)

   On Galaxy, tap the shared terminal to open the native keyboard. AppShare fits that window above the keyboard and places Tab, Shift+Tab, Ctrl, navigation and symbol keys in a row above it. Swipe sideways on the row to reveal more keys. Supported Macs also offer tmux pane shortcuts. Committed typing and dictation go to the selected terminal. Use **Go** or **Return** to send Return. Clipboard sharing requires separate consent. Use **Stop Sharing** in the Mac menu to end a share.

On iPhone or iPad, touch and hold a paired Mac’s row or tile and choose **Copy Connection Link**.
Open that link from another app or a Shortcuts **Open URLs** action to connect on the local network.
Links can use the copied Mac ID or a saved LAN address, for example
`appshare://connect?address=my-mac.local`. If another Mac is connected, AppShare asks before switching.

## Change views and browse window previews

In **App Windows**, choose the Mac window you want to share. On Galaxy, tap the app title to choose another app. When the app has several shared windows, use the window tabs to switch between them. The Dock at the bottom of the picture opens when you tap the small handle or swipe up from it. With a current Mac it shows the Mac’s own Dock apps, in the Mac’s order and with their icons, a dot under each app that is running: tap one to share that app’s window (a closed app opens first). **Other Apps** opens the window picker, and **Windows** shows a tile for each of the shared app’s windows, with a dot under the one shown (**Apps** goes back). With an older Mac the Dock shows the window tiles and **Other Apps** only.

In **Full Screen Mirror**, the Mac display fills the screen, cropped at two edges; drag with two fingers to see the rest, or tap **Fit** in the toolbar to see the whole display (**Fill** goes back). To open the Dock along the bottom, tap the small handle at the bottom of the picture, swipe up from it, or tap **Display**. With a current Mac it shows the Mac’s own Dock apps, in the Mac’s order and with their icons, a dot under each running app; with Control on, tap one to bring it up on the Mac, or to open it if it is closed. Its **Display** button shows the desktops and displays instead (**Apps** goes back): one numbered tile per desktop of the shown display, with a dot under the current one, and the displays first when there is more than one. The Dock also repeats **Fit**, **Keyboard** and **Settings**. It hides after a pick, a tap outside it, or 3 seconds without a touch; a tap on the picture hides it and also reaches the Mac. With an older Mac the Dock shows the desktops and displays only. When the Mac cannot identify its Spaces, the Dock still has the displays, if there is more than one, and the toolbar’s actions. When AppShare lacks Accessibility on the Mac, the Dock shows only the Mac’s pinned apps and says so.

**Views** changes modes. **Keyboard** opens the device keyboard for the focused Mac control. To click, type, or switch Spaces, allow Accessibility for AppShare on the Mac. Mirror settings also include zoom and **Hear Mac Audio**.

Open **Window Previews** to browse windows across the Mac’s displays. When macOS can verify a minimized window or a window on another Space, it can appear in the gallery. If macOS provides no usable image, the card shows the window’s name and its preview status.

## Close a shared window or quit its app

During a controlled app share on Galaxy, iPhone, or iPad, open **Session controls**.
Choose **Close Window** to close the shared window, or **Quit App…** and confirm to request a
normal quit of that app. Quitting can close every window of the app. macOS can ask you to save
changes, and AppShare exposes the controls of a dialog attached to the shared window. A prompt
on a different window may need to be answered on the Mac.

## Send a file from the Mac

Connect a paired Galaxy, iPhone, or iPad in AppShare. In the Mac menu, choose **Send File…**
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
device selected in Settings. Use **Install or Refresh** once to install the viewer with update support
and sign it for that device.

With the viewer connected to the paired Mac, open **Session controls → Update from your Mac**
and choose **Install Update** when a newer staged build is available. The Mac installs it with
the existing developer profile. The device must be reachable by Xcode and have Developer Mode
enabled. AppShare may close during installation.

## Use the Terminal panel

Connect from a paired iPad, iPhone, or Galaxy, then choose **Terminal** on the connected viewer.
The shell runs as your Mac user and opens in a full-screen workspace. Terminal supports colored
output, scrollback, interactive programs, and live sizing. With Terminal open, the keyboard goes to the shell.
Swipe the key row above the keyboard for shell symbols, Ctrl‑C, Shift‑Tab, navigation, and F1–F12.
On iPad and iPhone, touch and hold the Terminal keyboard button to switch key layouts. In iPhone’s book pose, AppShare uses Extended Keys to keep the row clear of the hinge.

Touch and hold terminal output to select a word. Drag the handles to select across lines, then use **Copy**, **Copy Line**, or **Select All**. Use **Text Actions** on iPhone and iPad for paste and links. On Galaxy, use **Paste** on the key row or **Links…** in Terminal’s text actions menu. Web links open after you choose them.
Paste sends text from your device’s clipboard only when you choose **Paste**.

Switching away from **Terminal** leaves the shell running on the Mac. With current viewer and signed Mac builds, the Mac keeps detached sessions for up to 30 minutes, including while AppShare is closed. Choose **Terminal** on the same paired Mac to resume with recent output. Unlock the Mac before resuming. Restarting macOS ends the session.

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

If AppShare cannot verify the Screen Sharing connection, open the signed copy in **Applications**. In **AppShare Settings → Connection**, turn on **Verify remote screen sign-in**. Approve AppShare in **System Settings → General → Login Items & Extensions** when prompted. The helper checks both ends of AppShare’s own local connection and returns a yes or no. You can turn it off in AppShare Settings.
