# Changelog

All notable changes to AppShare are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## 0.7.3, iOS build 376, Android build 377

Prerelease [v0.7.3-rc.1](https://github.com/alexfoxtm/appshare/releases/tag/v0.7.3-rc.1) for the iPhone, iPad, and Galaxy. The Mac tag is `mac-v0.7.3-rc.1`, build 378. Desktop switching stays off. 0.7.2 was not shipped.

### Added

- Send files opens the device files browser. An empty list says "No files found". A failed list says "Files unavailable", the reason, and Try again (#60, `4c83bafe`).
- Mirror controls sit in the Duo side bar when the system reports a left or right edge, the hinge is open, and the screen is wider than it is tall. Otherwise they stay in one horizontal strip. A left rail keeps the window list wide enough to tap (#54, `ce08ecc1`).

### Fixed

- The loading screen and the loading App bar action expose the name already on screen (`8b70384b`, `1e12c50b`).
- A failed observability export runs the export, shows the reason under the button, and keeps the previous report (#65, `152db4d9`).
- Android Mirror controls have names for TalkBack (#63, `da669397`).
- iOS zoom animates when motion is allowed (#50, `094a2735`).
- A failed terminal keeps its session and its reason (#59, `109783dd`).
- An empty nearby Mac list can be tried again (#57, `fac10171`).
- Settings controls and the root tab lists have names (`123c52ac`, `2bf02648`).
- The mirror overlay does not retry on a metered path (`8cf83a8c`).

### Changed

- The iPhone and iPad app is the T3 app in `apps/mobile`. A Sill iOS build is refused (`e5b41ae7`).

Known issues: a refused share is not shown, and the incoming-share plugin stays off (#61). Restoring the previous Mac input after the host dies during a phone-microphone session is still open (#48). A failed folder inside the files browser can look empty. Naming the phone layout regions has no reachable screen (#64).

## 0.7.1, build 374

Prerelease [v0.7.1-rc.1](https://github.com/alexfoxtm/appshare/releases/tag/v0.7.1-rc.1) for the iPhone, iPad, and Galaxy. The Mac tag is `mac-v0.7.1-rc.1`. Desktop switching stays off.

### Security

- Pairing with the six-digit code now runs a password-authenticated exchange (`PairingPAKE`, CPace-style over X25519) instead of a PBKDF2-derived HMAC, on the iPhone, the iPad and the Galaxy. The code picks a generator that is mapped onto Curve25519 with Elligator2, so the Mac's answer never tells a curve point from a twist point, and an intercepted transcript can no longer be ground offline against the 10⁶ codes: each guess is an online attempt against the Mac's five-try window, and the six-digit comparison stays as a second guard. Each started exchange spends one of those tries, even if it is dropped. The QR path is unchanged. A device that has not updated cannot pair with the code.

### Added

- The window chooser offers installed apps. A row shows the icon, the name, and "No open window". A press opens that app and does not switch desktops (`c45a0eaa`, `3ef71185`, `bf4b3e18`).
- The session controls include the phone microphone (`b416f126`, `c95a8622`, `88a30ad2`, `6974d14d`).
- Zoom In, Zoom Out, Fit, and Fill animate when motion is allowed (`0bb130a8`, `9eb579ff`).

### Fixed

- Send Files keeps its reason when the app returns to the foreground (`687c6fbb`).
- When another phone takes the microphone, this phone is told once (`49062850`, `13d08d7b`).
- An animated Fill draws at its real zoom until the picture covers the pane (`2b68b164`, `896bc89a`).

## 0.7.0, build 372

Prerelease [v0.7.0-rc.1](https://github.com/alexfoxtm/appshare/releases/tag/v0.7.0-rc.1) for the iPhone, iPad, and Galaxy. The Mac tag is `mac-v0.7.0-rc.1`. Desktop switching stays off.

### Added

- Send files from the iPhone, iPad, or Galaxy to the paired Mac. A send keeps going through a lock or a short time in the background (`33555752`, `07652efd`, `4dfc686e`).
- A window row can show a still of that window (`210bf8ee`, `887c6f15`).
- Paste the clipboard into the paired Terminal on iOS and Android (`c6a0aad2`, `c733e658`).
- On iOS, select text from the Mac's picture (`2e4ef257`).
- A double-tap returns a zoomed drawing to its own base, and a settled pinch asks for one new keyframe (`9b5b831a`, `40e6960f`).

### Fixed

- Choosing a window uses the pictures the chooser is already holding (`5251e310`).
- The Recents preview is taken again when Mirror comes to the front, and a held frame is dropped when it leaves (`83b31818`).
- iOS text entry sends finished text, and a replacement is repaired instead of the whole composition being sent again (`6306b6c1`, `4d765cb4`).
- The last picture stays up while the next window opens (`ea0eb966`).
- The opening hold ends when the app resigns. On Android it also ends with its frame and its deadline (`6669523b`, `745fc799`).
- Sound stops when the Mac's audio route goes away. A format the phone cannot play no longer ends the live sound or leaves it on in silence (`5f1bd4a0`, `2626b275`, `f4d941cf`, `e63af012`).
- A Fold keeps its zoom inside the new display's range (`4eeee940`).
- A capture start that never answers says so. A running window share retries three times, so recovery stays near half a minute instead of about a minute (`5ccf4883`, `2abfb279`).
- Stop Control stays off across quit, update, and a Mac restart until Allow Control or the pairing is removed. A stopped device is offered only Mirror (`767dafea`, `d56f79b4`).
- Settings groups have names for VoiceOver. On the Mac, a menu item's explanation stays in VoiceOver's reach below macOS 14.4 (`331c7f88`, `b87bbee7`).
- An arriving screen-recording permission is announced, with a hint on the firewall and host-door buttons (`8f1cc3e6`).

### Changed

- A Space overview that arrives late is dismissed, and Stop Control is kept if the Space changes. The Space switch stays off (`2201f5e3`, `08736384`).
- Asking for a still no longer drops the icons already on the window list (`245e6506`).
