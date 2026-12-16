# AppShare

AppShare puts your Mac on your phone. You can watch a display or a single window, and when the Mac allows it, use it: tap, type, switch desktops. One Mac at a time.

## What you need

- **On the Mac**: AppShare, open and unlocked. Allow **Screen Recording** and **Accessibility** for AppShare in **System Settings → Privacy & Security**.
- **On the phone**: AppShare, with **Local Network** allowed on iPhone or **Nearby devices** allowed on Android.
- **To pair nearby**: both devices on the same Wi-Fi.
- **Away from home**: **AppShare Network** signed in on both devices with the same account.

Keep the Mac awake while you mirror.

## Pair your Mac

1. On the phone, open **Add Mac** (the + on the Macs screen).
2. On the Mac, open **AppShare → Pair Device…** for Wi-Fi pairing, or **Settings → AppShare Network → Pair Device…** for network pairing.
3. On the phone, tap **Find nearby Macs** for Wi-Fi pairing, or scan the QR code on iPhone for network pairing.
4. Both screens show six digits. If they match, confirm on the phone and on the Mac.

Pair only devices you trust: a paired device can control your Mac and open a Terminal on it. Saved Macs stay hidden while the phone is locked.

## Open a Mac

The Macs screen keeps your paired Macs under the **Favorites**, **Devices** and **Windows** tabs, with search and a grid or list layout.

- Tap a Mac to start mirroring its screen.
- In the **Windows** tab, tap a Mac to choose one of its windows.
- The row's action button does the other: choose a window in the Devices tab, or mirror the whole screen in the Windows tab. A row also offers **Open Terminal** and a favorite star; swipe it to **Forget**.
- **Nearby Macs** (iPhone) lists the Macs seen on your Wi-Fi. Finding a Mac does not pair it.

## See a display or one window

- Tap **Display** in the mirror bar to list the Mac's displays. The last used display is marked, but nothing is shared until you pick it.
- **Match** is a display the Mac makes for your phone, sized to the picture area on your phone. Pick it for a phone-sized Mac desktop.
- For one window, open **Window** from the ⋯ menu (or start from the Windows tab) and pick a window. Use **Load more** when the Mac has more windows than the first page.
- A window share shows that one window only. It has no Trackpad and no key row.

## Control the Mac

Watching is always possible; control is not automatic.

- Tap **Request control**. On Android the stage also shows this button when there is room; on iPhone it lives in the ⋯ menu.
- The Mac asks you to allow it. Until it does, the phone says it is waiting.
- Control is for a whole display, not a single window.
- With control you can tap and drag on the Mac, type with the keyboard, and open the key row.
- To give control back, switch to another display or disconnect. The Mac can also end it.
- A locked Mac, or one where someone else is signed in, cannot be controlled.

## Touch and type

**Direct Touch** (the default) makes your finger the pointer. **Trackpad** moves a cursor with relative finger travel. The switch appears only while you control a whole display; see [Mirror input modes](./input-modes.md) for the gestures.

With control:

- The keyboard button opens your phone keyboard so you can type on the Mac.
- **⋯ → Keys** opens the key row: Esc, Tab, arrows, Return, forward delete, Home, End, Page Up and Page Down, F1–F12, sticky ⌘ ⌥ ⇧ ⌃ modifiers (the shortcut letters appear once one is on), and paste from the clipboard.
- Hold an arrow, forward delete or Page Up/Page Down to repeat it. Other keys, including Esc, Tab, Return, Home and End, send once. With a screen reader on, holds do not repeat.
- **Mac audio** plays the Mac's sound on the phone. **Phone mic for Codex** sends your voice to the Mac.

## Zoom and size

- Pinch to zoom the picture on your phone only; it never changes the Mac's stream. Taps still land where you tap.
- **Fit** shows the whole picture; **Fill** fills the screen and may crop the edges. Tap the zoom chip (for example "Zoom 2×") to return to Fit. See [Mirror zoom](./zoom.md).
- With **Match**, **Gather windows on Match** (on by default in ⋯) brings the Mac's windows onto the Match display once you control it. **Use only this display** keeps them there until you disconnect or use the Mac; **Restore Mac windows** puts them back.

## Quality

Open **⋯ → Quality**. It appears only when the Mac shares its quality settings.

- Presets run from Low to Extreme, plus **Auto** to follow the Mac. Only the presets your Mac supports are listed, each with its rate.
- **Quality** sets the Mac for every device, and the stream restarts for a moment. If the Mac refuses a value, it keeps the previous one and the note says so.
- **Frame rate** and **Resolution** on the main menu cap this phone's stream. Inside Quality, the Mac's own frame rate and capture scale (Retina or Standard) are set for every device.
- Away from home, the Quality pick sets the away-from-home quality.

## Nearby, Wi-Fi and AppShare Network

- On the same Wi-Fi, the phone reaches the Mac directly. This needs Local Network (iPhone) or Nearby devices (Android) allowed.
- Away from home, both devices connect through **AppShare Network**. Sign in on both with the same account. The Mac still has to be awake.
- **Settings → AppShare Network** shows the account, the path in use (local, AppShare Network or a relay) and its measured round trip. **Stop** disconnects this device but keeps you signed in. **Sign Out** removes the sign-in; saved Macs stay.

## On the Mac while shared

The Mac shares the display or window you picked; with Match it also has an extra phone-sized display. It asks before it gives control. It can take control back or stop sharing at any time, and the phone says so. Disconnecting on the phone stops the mirror there, and the Mac keeps running.

## Remove a Mac or a device

- **On the phone**: swipe a saved Mac's row, tap **Forget**, then confirm. This forgets it on this phone; a saved display or quality pick may linger.
- **On the Mac**: open **Settings → Devices** and remove this phone to revoke its access.
- **AppShare Network**: **Sign Out** on the device whose sign-in you want to remove.

## When it doesn't work

The mirror screen names the problem and the next step. Common ones:

- **Can't reach this Mac**: put both devices on the same Wi-Fi, or sign in to AppShare Network on both. Wake and unlock the Mac. If the pairing changed, pair again.
- **The Mac is busy**: close the other Mirror connection.
- **No picture**: the Mac may not be sharing yet, the shared window may have closed, or this build may not display the shared picture. Pick a display again from **Display**.
- **Control isn't offered**: allow Screen Recording and Accessibility on the Mac, allow control on the Mac when it asks, and remember that a single window cannot be controlled. A locked Mac cannot be controlled either.
- **Permission card**: for this phone's Local Network or Nearby devices permission, tap **Open Settings**. A Mac permission has to be changed on the Mac.
- Mirroring stops when the app goes to the background.

## iPhone and Android

Both phones mirror and control the same way, with these differences:

- iPhone can scan the AppShare Network pairing QR code. Android pairs over Wi-Fi only, and that needs Android 14 or later.
- iPhone asks for **Local Network**; Android asks for **Nearby devices**.
- On Android, the stage shows a **Request control** button when there is room, and the system Back button closes an open card first. On iPhone, Request control is in the ⋯ menu.

## One phone, one Mac

- One connection and one mirror view at a time: you cannot watch two Macs at once.
- No control without the Mac's consent, and none over a single-window share.
- No Trackpad or key row on a window share.
- Mirroring ends when the app goes to the background.
- Saved Macs are hidden while the phone is locked.
