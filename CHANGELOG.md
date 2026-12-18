# Changelog

All notable changes to AppShare are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## 0.7.4

Desktop switching stays off.

### Fixed

- A Mirror mic stop ends the phone session mic too: the session is disarmed, its default-input route ends, and the phone is told the microphone stopped (`e19ad365`).
- A failed microphone restore is tried again on an input change and at the next share (`eb3acbc3`).
- Pairing over Tailscale stays off the Duo fold (#196).
- A refused save keeps the file, and a plain disconnect clears the failure dialog (#175).
- Galaxy keeps a verified file across save recreation (#176).
- File ready is not cancelled by an outside tap (#174).

### Changed

- The Mac host starts a detached microphone keeper that restores a left microphone route once when that host is gone, unless another AppShare host is running (`f0d0fd58`).
- More checks now prove themselves with mutants: approval, file outcomes, file transfer, browser view, pairing PAKE, microphone trust, installed chooser, keychain startup, phone-mic indicator, running apps, file upload, adaptive frame gate, agent app reveal, build number and design tokens. The remaining parked mutants are still open (#78).
- The session pill holds open for the tour (#156).
- Send File to Mac is a full Settings row (#185).
- Settings text column uses the gutter (#186).
- The pairing path toggle disables while pairing (#194).
- Approve sudo is a VoiceOver modal (#167).
- Approval stays off the Duo fold (#168).
- Mac tile text wraps at accessibility sizes (#169).
- Windows and Apps buttons are 44 pt (#165).
- App Windows cards stay off the fold (#166).
- iPad Settings and connect headings clear the window buttons (#154, #155).

### Known issues

Still open, several needing device acceptance: #176, #175, #174, #169, #168, #167, #165, #157, #156, #148, #142, #141, #136, #132, #131, #81, #80, #64, #61, #48, #101, #78.

## 0.6.2, build 293

- Full Screen Mirror fills the viewer by default. Switch to Fit to see the entire display. Each viewer remembers the setting.
- Open the bottom Dock to switch displays or Mac desktops. It closes after a selection or three seconds of inactivity. Desktop tiles use labels. Window previews remain available in the app picker.
- In App Windows, the Dock lists the shared app’s windows and includes an Other Apps tile.

[Build 293 release notes](https://github.com/alexfoxtm/appshare/releases/tag/v0.6.2-293)

## [0.6.2] — build 184 for iPhone and iPad

Installed on iPhone Duo and MJ iPad on 2026-12-02. [iOS release v0.6.2-184](https://github.com/alexfoxtm/appshare/releases/tag/v0.6.2-184)

### Added

- Remove an individual local address from a saved Mac while keeping its pairing and advertised addresses. An address card closes if its pairing is replaced.

## [0.6.2] — build 182 for Mac, iPhone, and iPad

Installed on Mac Studio, iPhone Duo, and MJ iPad on 2026-12-02. [Release v0.6.2-182](https://github.com/alexfoxtm/appshare/releases/tag/v0.6.2-182)

### Added

- **AppShare viewer:** Drop one file on the shared picture and confirm the upload to the paired Mac’s approved folder. Both sides check the same upload grant, so a destination change or Mac lock invalidates an old drop.

## [0.6.2] — build 181 for Mac

Installed on Mac Studio on 2026-12-02. [Mac release v0.6.2-181](https://github.com/alexfoxtm/appshare/releases/tag/v0.6.2-181)

### Fixed

- When two instances of an app share the same identifier, Virtual Display follows the selected window and its verified attached dialogs.
- Capture switches release held mouse buttons at the current pointer. A queued release must match the viewer that holds the button or its verified successor.
- If Virtual Display falls back to capturing a window in place, AppShare verifies the window’s identity before sending input or running a window action.

## [0.6.2] — build 180 for iOS

Installed on iPhone Duo on 2026-12-02. [iOS release v0.6.2-180](https://github.com/alexfoxtm/appshare/releases/tag/v0.6.2-180)

### Fixed

- Disconnect is the first action in the shared window’s three-dot Session controls menu on every iPhone layout, including the Duo’s unfolded display. Selecting it opens the confirmation for the current connection.

## [0.6.2] — build 179 for Mac

Installed on Mac Studio on 2026-12-02. [Mac release v0.6.2-179](https://github.com/alexfoxtm/appshare/releases/tag/v0.6.2-179)

### Fixed

- AppShare starts restoring a shared window to its original frame when the viewer’s connection closes, including after a force-quit.
- A fast reconnect keeps the original window and control permissions. AppShare finishes its bounded iTerm2 Maximized restore before fitting that window again.

## [0.6.2] — build 178 for iOS

Installed on iPhone Duo on 2026-12-02. [iOS release v0.6.2-178](https://github.com/alexfoxtm/appshare/releases/tag/v0.6.2-178)

### Fixed

- On short iPhone layouts, Disconnect is first in the shared window’s three-dot Session controls menu. Secondary actions stay available in native submenus.

## [0.6.2] — build 176

Installed on 2026-12-02. Mac, iPhone Duo, MJ iPad, and Galaxy Z Fold 8 all use build 176.
The fork release is [v0.6.2-176](https://github.com/alexfoxtm/appshare/releases/tag/v0.6.2-176).

### Fixed

- **Mac Running list:** a regular app that macOS reports without a process id, including Claude Desktop, stays in the list. A helper window grouped under that app can be picked, including for Virtual Desktop, and the choice uses the helper's real process.
- **iPhone and iPad:** the Mac menu button stays available to VoiceOver.
- **Apple viewer:** Spanish and ISO keyboards keep their key repeat, and a zoomed Picture in Picture crop stays with the encoder that sent it.

## [Unreleased]

### Added

- **Mac:** Opt in to adaptive frame pacing for quiet shared app windows in Streaming settings.

- **Mac:** A compact menu prioritizes sharing and device actions. Settings opens to a directory of all sections.
- **iPhone Duo and iPad:** Check for and install a newer staged build from Session controls on a configured development device.
- **Galaxy, iPhone Duo, and iPad:** Close Window and Quit App… are available directly in Session controls during a controlled share.

- **Galaxy:** Check, download, and install a newer signed AppShare build from your paired Mac over AppShare Network.

- **Galaxy, iPhone Duo, and iPad:** Ask to quit the shared Mac app from the Shared Window menu. macOS handles any save prompts.

- **iPhone Duo and iPad:** Receive a file from a paired Mac and save it through the system Files picker.

- **Galaxy and iPad:** Terminal opens an interactive Mac shell beside the shared app. The Mac's
  **Allow Terminal on paired devices** setting enables access for paired devices. The Mac menu
  can end active terminal sessions.

- **Mac:** Permissions now guides you through screen capture, Accessibility, local discovery, clipboard access and iTerm2 Automation. It updates as access changes and offers to reopen AppShare after Screen Recording setup.
- **Galaxy and iPad:** Camera and microphone setup now explains why AppShare needs access and links to app settings when needed. Galaxy has an app permissions checklist on the Mac chooser. iPad also guides you through Local Network access for discovery.

- On Galaxy and iPad, focused text fields and supported password fields such as the
  Passwords unlock field open the keyboard when the Mac window is shared with control enabled.
  Tap an already focused field to reopen its keyboard. The stream header’s keyboard button
  also lets you type into the focused control.

- **Galaxy and iPad:** Tabs in the stream header, one per window of the shared Mac app, switch windows on the current connection.
  The active tab is highlighted, tabs keep their order, and windows that open or close appear and disappear.
  With one window, or when the header is too narrow, the tabs hide and Switch Window stays in the overflow menu.

- **Galaxy and iPad:** Switch Window lists the shared Mac app's windows and changes the picture on the existing connection.

### Fixed

- Switching between windows of the shared Mac app keeps the previous picture visible on iPad while
  the new stream starts. Galaxy waits for decoded video before changing the picture size. The Mac
  skips the resize settle delay when the shared window already fits.

- **Mac:** Builds and deployments verify the required Apple Development signature, including the
  sign-in verifier, so updates keep the app's Keychain and macOS permission identity.
- **Mac:** The LAN listener starts while AppShare waits for Keychain approval. Pairing stays closed
  until AppShare can read its existing identity and paired devices.

- **iPad:** Choose App keeps your selection while the shared app follows another window and waits out
  the Mac’s cooldown before reloading. Window changes can recover from a brief connection drop.
  Switch Window uses the same titles as the tabs, and the active tab scrolls into view when the header resizes.

- **Galaxy and iPad:** Choose App opens a running Mac menu bar app such as Tailscale on the first try more reliably.
  It waits for the app's window after reopening it and after using its menu bar item. If a selected window moves
  during setup, AppShare retries sharing that exact window once.

- **Galaxy and iPad:** Choose App now tries to open the main window of a running Mac menu bar app when it has no window.

- **Galaxy and iPad:** Switch Window becomes available again when the target closes or the Mac declines the switch.

- **Mac:** the log line for a failed Choose App selection or window switch includes the note sent to the device and the stage that failed.

- **Galaxy and iPad:** AppShare follows newly visible windows of the shared Mac app, including reopened windows and windows that Accessibility cannot list.

- **Galaxy and iPad:** Panel clicks can follow a sibling that gains focus while already in front.
  Expired Choose App offers no longer delay the switch. On iPad, an incoming follow cannot replace
  an explicit window choice.

- **Mac:** taps and scrolling can reach shared agent windows and floating panels, including untitled windows.

- **Mac:** sideways scrolling in a shared window works again, including on Retina displays.
  The pointer stays where it was after the scroll, and a real scroll on the Mac still stops
  the remote session.
- **Mac:** the full check suite runs again and covers those scoped wheel events (97 checks).
