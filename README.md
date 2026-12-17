# AppShare

<p align="center">
  <img src="./assets/prod/appshare-web-icon-192x192.png" width="80" height="80" alt="AppShare logo" />
</p>

AppShare puts your Mac in your hand. It shows a Mac display or a single Mac window on your **iPhone**, **iPad**, or **Galaxy**, and lets you use it: tap, scroll, type, open the Terminal, send files, and hear the Mac's sound. The **Mac** runs the host app; the phone or tablet is the viewer.

This is the mobile client of the AppShare fork, built from the T3 Code source. It is an unofficial fork and is not affiliated with, endorsed by, or maintained by T3 Tools, Inc.

[Releases](https://github.com/alexfoxtm/appshare/releases) · [0.7.0 guides](./docs/guides/README.md) · [User guide](./docs/user/appshare.md) · [Report a bug](https://github.com/alexfoxtm/appshare/issues)

## What's in 0.7.0

The [0.7.0 changelog](CHANGELOG.md) has the full list. These are the features it adds or fixes, each with a guide:

| Feature | Guide |
| --- | --- |
| Send files from the phone to the paired Mac | [Send files](./docs/guides/send-files.md) |
| Window stills in the chooser, without dropping icons | [Window stills](./docs/guides/window-stills.md) |
| Paste into the paired Terminal on iOS and Android | [Terminal paste](./docs/guides/terminal-paste.md) |
| Select text from the Mac picture on iOS | [Select text](./docs/guides/select-text-ios.md) |
| Double-tap to reset zoom, one keyframe after a pinch | [Zoom and keyframe](./docs/guides/zoom-and-keyframe.md) |
| A window pick uses the pictures the chooser holds | [Chooser pictures](./docs/guides/chooser-pictures.md) |
| The Recents preview on Android | [Recents preview](./docs/guides/recents-preview.md) |
| iOS text entry sends finished text, repairs a replacement | [Typing on iOS](./docs/guides/ios-text-entry.md) |
| The last picture stays up while the next window opens | [Picture while opening](./docs/guides/picture-while-opening.md) |
| The opening hold always ends | [Opening hold](./docs/guides/opening-hold.md) |
| Sound follows the Mac's audio route | [Audio route](./docs/guides/audio-route.md) |
| A folding Galaxy keeps its zoom in range | [Zoom on a folding Galaxy](./docs/guides/fold-zoom-range.md) |
| A capture start that never answers says so; three retries | [Capture retry](./docs/guides/capture-retry.md) |
| Stop Control stays off until Allow Control | [Stop Control](./docs/guides/stop-control.md) |
| VoiceOver names for settings groups and Mac menu help | [VoiceOver names](./docs/guides/voiceover-names.md) |
| An arriving screen-recording permission is announced | [Permission announcement](./docs/guides/screen-recording-announcement.md) |
| A late Space overview is dismissed; the Space switch stays off | [Space overview](./docs/guides/space-overview.md) |

Desktop switching stays off in 0.7.0. The Space switch stays off too.

## Install 0.7.0

Download the 0.7.0 prerelease from GitHub:

- iPhone, iPad, and Galaxy: <https://github.com/alexfoxtm/appshare/releases/tag/v0.7.0-rc.1>
- Mac host: `mac-v0.7.0-rc.1`, next to the phone prerelease on the [Releases](https://github.com/alexfoxtm/appshare/releases) page.

The Apple build is signed for the supported devices. On Galaxy, install the APK from the release. On the Mac, open the Mac package from the same release and allow Screen Recording and Accessibility in **System Settings → Privacy & Security** when asked.

## Pair your Mac

1. Put the Mac and the phone on the same Wi-Fi.
2. On the Mac, open **AppShare → Pair Device…**
3. On the phone, tap **Add Mac → Find nearby Macs**, choose your Mac, and scan the code it shows.
4. Both screens show six digits. If they match, accept on the phone and press **Trust** on the Mac.

Away from the Mac's Wi-Fi, pair over **AppShare Network** instead: sign in to the same account on both, open **Settings → AppShare Network → Pair Device…** on the Mac, then scan the code from the phone. Pair only devices you own: a paired device can control the Mac and open a Terminal on it.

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

## Build the mobile app

The fork can generate native projects and bundle the mobile app. Pairing with a Mac and live Mirror streaming still require host and native integration.

AppShare 0.7 disables incoming shares on iOS and Android. Use a clean prebuild to remove previously generated share-sheet entries. Save any local changes in `apps/mobile/ios` and `apps/mobile/android` before running this command, which recreates those projects.

```bash
pnpm install
cd apps/mobile
pnpm exec expo prebuild --clean --no-install
```

## Contributing

- Read [CONTRIBUTING.md](./CONTRIBUTING.md) before you report a bug or open a pull request.
- Build from source with the [development runbook](./docs/operations/00_development.md#first-checkout). The [architecture overview](./docs/internals/01_architecture.md) explains how it works.

## License

The source code in this repository is licensed under the [MIT License](./LICENSE), including the upstream copyright notice required by its terms.

This is an independent fork. Its name, artwork, and identity are its own; no rights to any third party's trademarks, branding, or trade dress are granted by the MIT license. See [TRADEMARK.md](./TRADEMARK.md) for the upstream trademark and branding policy this fork follows.
