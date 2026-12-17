# AppShare

<img src="assets/appshare-logo.svg" width="276" height="78" alt="AppShare logo">

Use a Mac window on your iPhone Duo, iPad Pro, or Galaxy Fold. Tap, scroll, type, and use a trackpad from the device in your hand.

[Releases](https://github.com/alexfoxtm/appshare/releases) · [Get started](#get-started) · [User guide](docs/USAGE.md) · [Build and install](docs/BUILD.md) · [Report a bug](https://github.com/alexfoxtm/appshare/issues)

## What you can do

- **Share a window.** Choose an open app or launch an installed app, then use its Mac controls from a paired device.
- **Work with touch and keys.** Scroll with a finger, pinch to zoom, open the device keyboard, or use the on-screen trackpad.
- **Use a Mac shell.** Open Terminal with colored output, scrollback, extended keys, and session reconnection.
- **Move files and audio.** Send a file from the Mac, hear the shared app, or use the device as a microphone with the relevant permissions enabled.
- **Connect across networks.** Pair locally, then use AppShare Network with your Tailscale account for supported remote workflows.

## Screenshots

<table>
  <tr>
    <th>Choose what to share</th>
    <th>Control an active share</th>
  </tr>
  <tr>
    <td><img src="docs/screenshots/mac-connected.png" width="420" alt="AppShare’s Mac panel with a paired demo iPad and Share Window, Pair Device, and Send File controls"></td>
    <td><img src="docs/screenshots/mac-sharing.png" width="420" alt="AppShare’s Mac panel sharing a Safari Project notes window with a demo iPad, with Stop Sharing available"></td>
  </tr>
</table>

<details>
  <summary>Galaxy Fold session controls</summary>
  <p><img src="docs/screenshots/galaxy-controls.png" width="480" alt="AppShare on an unfolded Galaxy shows Choose App, zoom, trackpad, Settings, and Disconnect controls for a demo window."></p>
</details>

The Mac and Galaxy screenshots show the published interface using demo devices and window titles.

## Get started

1. **Install the Mac host and a viewer.** Mac packages are available under [Releases](https://github.com/alexfoxtm/appshare/releases). The [installation guide](docs/BUILD.md) covers the signed iPhone/iPad workflow and the Galaxy APK build.
2. **Allow screen access on the Mac.** AppShare needs Screen Recording to show windows and Accessibility to click, scroll, and type. Allow Local Network access when macOS or your viewer asks.
3. **Pair your device.** Choose **AppShare → Pair Device…** on the Mac. In the viewer, choose **Add a Mac… → Scan the code**, or enter the displayed pairing code.
4. **Choose a window.** Connect to the Mac and select an app from **Running** or **All Apps**. You can also choose **Share Window…** from the Mac panel.

The Mac must be awake and unlocked for a normal window share. A supported Mac text field can open the device keyboard when tapped. The toolbar keyboard button is available for manual typing.

### Requirements

| Component | Minimum |
| --- | --- |
| Mac host | macOS 14 or later |
| Apple viewer | iOS or iPadOS 17 or later |
| Android viewer | Android 11 or later |
| Connection | Local pairing, or a configured AppShare Network connection |

The project’s device qualification focuses on Mac, 13-inch iPad Pro, iPhone Duo, and Galaxy Fold. See [qualification results and known limits](docs/QUALIFICATION.md) for the behavior exercised on each platform.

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
./scripts/build-ipad.sh simulator
```

Each build command prints its output path. Apple builds require Xcode and the configured signing workflow for hardware packages. Galaxy builds require the Android SDK, NDK, and JDK. The [build guide](docs/BUILD.md) gives exact toolchain versions, signing requirements, verification commands, and installation steps.

## Project and upstream sources

AppShare is maintained in this repository with its own app identities and pairing. Its Mac host and Apple viewer build on [Saffsanity/Sill](https://github.com/Saffsanity/sill). The Android viewer builds on Sill Android source. Upstream licenses and notices are retained with the vendored source.

UI design reference: Porthole by iamngoni (github.com/iamngoni/porthole)

[Source revisions and credits](UPSTREAMS.md) · [Architecture](ARCHITECTURE.md) · [Design system](design/README.md) · [Qualification](docs/QUALIFICATION.md)
