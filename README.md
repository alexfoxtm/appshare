# AppShare

<img src="assets/appshare-logo.svg" width="276" height="78" alt="AppShare logo">

Use a Mac window on your iPhone, iPad, or Galaxy. Tap, scroll, type, and use a trackpad from the device in your hand. The Mac runs the host app and the phone or tablet is the viewer.

[Releases](https://github.com/alexfoxtm/appshare/releases) · [Get started](#get-started) · [User guide](docs/USAGE.md) · [0.7.0 guides](docs/guides/README.md) · [Build and install](docs/BUILD.md) · [Report a bug](https://github.com/alexfoxtm/appshare/issues)

## What's in 0.7.0

The [0.7.0 changelog](CHANGELOG.md) has the full list. Each feature has a guide:

| Feature | Guide |
| --- | --- |
| Send files from the phone to the paired Mac | [Send files](docs/guides/send-files.md) |
| Window stills in the chooser, without dropping icons | [Window stills](docs/guides/window-stills.md) |
| Paste into the paired Terminal on iOS and Android | [Terminal paste](docs/guides/terminal-paste.md) |
| Select text from the Mac picture on iOS | [Select text](docs/guides/select-text-ios.md) |
| Double-tap to reset zoom, one keyframe after a pinch | [Zoom and keyframe](docs/guides/zoom-and-keyframe.md) |
| A window pick uses the pictures the chooser holds | [Chooser pictures](docs/guides/chooser-pictures.md) |
| The Recents preview on Android | [Recents preview](docs/guides/recents-preview.md) |
| iOS text entry sends finished text, repairs a replacement | [Typing on iOS](docs/guides/ios-text-entry.md) |
| The last picture stays up while the next window opens | [Picture while opening](docs/guides/picture-while-opening.md) |
| The opening hold always ends | [Opening hold](docs/guides/opening-hold.md) |
| Sound follows the Mac's audio route | [Audio route](docs/guides/audio-route.md) |
| A folding Galaxy keeps its zoom in range | [Zoom on a folding Galaxy](docs/guides/fold-zoom-range.md) |
| A capture start that never answers says so; three retries | [Capture retry](docs/guides/capture-retry.md) |
| Stop Control stays off until Allow Control | [Stop Control](docs/guides/stop-control.md) |
| VoiceOver names for settings groups and Mac menu help | [VoiceOver names](docs/guides/voiceover-names.md) |
| An arriving screen-recording permission is announced | [Permission announcement](docs/guides/screen-recording-announcement.md) |
| A late Space overview is dismissed; the Space switch stays off | [Space overview](docs/guides/space-overview.md) |

Desktop switching stays off in 0.7.0. The Space switch stays off too.

## What you can do

- **Share a window or a display.** Choose an open Mac app, then use its controls from a paired device.
- **Work with touch and keys.** Scroll with a finger, pinch to zoom, open the device keyboard, or use the on-screen trackpad.
- **Use a Mac shell.** Open Terminal with colored output, scrollback, extended keys, paste, and session reconnection.
- **Move files and play sound.** Send files between the Mac and the device, and hear the shared app's audio.
- **Connect across networks.** Pair locally, then use AppShare Network with your Tailscale account for supported remote workflows.

## Screenshots

<table>
  <tr>
    <th>AppShare on iPhone</th>
    <th>AppShare on Galaxy</th>
    <th>AppShare on the Mac</th>
  </tr>
  <tr>
    <td><img src="docs/screenshots/ios-home.png" width="240" alt="AppShare's device list on an iPhone, with no saved Macs and no personal content"></td>
    <td><img src="docs/screenshots/android-home.png" width="300" alt="AppShare's device list on a Galaxy emulator, with no saved Macs and no personal content"></td>
    <td><img src="docs/screenshots/mac-panel.png" width="360" alt="AppShare's menu-bar panel on the Mac, with no device connected"></td>
  </tr>
</table>

The screenshots show the demo builds with neutral window titles and no personal content.

## Get started

1. **Install the Mac host and a viewer.** Download the 0.7.0 prerelease: iPhone, iPad, and Galaxy from <https://github.com/alexfoxtm/appshare/releases/tag/v0.7.0-rc.1>, and the Mac from the `mac-v0.7.0-rc.1` tag next to it on [Releases](https://github.com/alexfoxtm/appshare/releases). The [installation guide](docs/BUILD.md) covers the signed Mac workflow and the Galaxy APK build.
2. **Allow screen access on the Mac.** AppShare needs Screen Recording to show windows and Accessibility to click, scroll, and type. Allow Local Network access when macOS or your viewer asks.
3. **Pair your device.** Choose **AppShare → Pair Device…** on the Mac. In the viewer, choose **Add a Mac… → Scan the code**, or enter the displayed pairing code. Both screens show six digits; accept on the device and press **Trust** on the Mac only if they match.
4. **Choose a window.** Connect to the Mac and select an app from **Running**. You can also choose **Share Window…** from the Mac panel.

The Mac must be awake and unlocked for a normal window share. A supported Mac text field can open the device keyboard when tapped. The toolbar keyboard button is available for manual typing.

Away from the Mac's local network, pair over **AppShare Network**: sign in to the same account on both, open **Settings → AppShare Network → Pair Device…** on the Mac, then scan the code from the device.

### Requirements

| Component | Minimum |
| --- | --- |
| Mac host | macOS 14 or later |
| Apple viewer | iOS or iPadOS 17 or later |
| Android viewer | Android 11 or later |
| Connection | Local pairing, or a configured AppShare Network connection |

The project's device qualification covers Mac, iPhone, iPad, and Galaxy. See [qualification results and known limits](docs/QUALIFICATION.md) for the behavior exercised on each platform.

## Common tasks

- [Share a window and type](docs/USAGE.md#using-appshare)
- [Open the Terminal panel](docs/USAGE.md#use-the-terminal-panel)
- [Send a file from the Mac](docs/USAGE.md#send-a-file-from-the-mac)
- [Update Galaxy from the Mac](docs/USAGE.md#update-galaxy-from-the-mac)
- [Update iPhone or iPad from the Mac](docs/USAGE.md#update-iphone-or-ipad-from-the-mac)
- [Connect across networks](docs/USAGE.md#use-appshare-across-networks)
- [Set up the microphone driver](mic/README.md)

## Build from source

```sh
git clone https://github.com/alexfoxtm/appshare.git
cd appshare
./scripts/build-mac-app.sh
./scripts/build-galaxy.sh
```

The iPhone and iPad are built from the T3 phone app. `scripts/build-ipad.sh`, `scripts/build-ipad-signed.sh`, and `scripts/stage-ipad-app.sh` refuse.

Each build command prints its output path. Apple builds require Xcode and the configured signing workflow for hardware packages. Galaxy builds require the Android SDK, NDK, and JDK. The [build guide](docs/BUILD.md) gives exact toolchain versions, signing requirements, verification commands, and installation steps.

## Project and upstream sources

AppShare is maintained in this repository with its own app identities and pairing. Its Mac host and Apple viewer build on [Saffsanity/Sill](https://github.com/Saffsanity/sill). The Android viewer builds on Sill Android source. Upstream licenses and notices are retained with the vendored source.

UI design reference: Porthole by iamngoni (github.com/iamngoni/porthole)

[Source revisions and credits](UPSTREAMS.md) · [Architecture](ARCHITECTURE.md) · [Design system](design/README.md) · [Qualification](docs/QUALIFICATION.md)
