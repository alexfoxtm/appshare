# Changelog

## Unreleased

- Add Update from your Mac over the paired AppShare session, with verified APKs and Android installation confirmation.

- Relative trackpad (Pad), including the trackpad on the free pane of a half-open Galaxy Fold.
  The picture stays off the hinge. A phone, the cover, and a flat fold keep the whole window.
- The streamed app's menus. Quit Shared App, in Menus › Shared Window, asks before it
  closes every window of that app. macOS may still ask to save.
- Clipboard sharing, off until you turn it on. The clipboard text is not stored.
- A normal text field for the software keyboard and dictation. Send types the text. Enter is the
  Return key and does not submit the field. A line break or a draft past 8192 UTF-8 bytes is
  rejected in the field.
- Hardware Ctrl-C and Ctrl-D are Control, so a terminal sees them as Ctrl. Ctrl sends ⌘ is an
  option and stays off until you turn it on.
- When the Mac is sharing one chosen window, the phone waits for that window and does not offer
  the Desktop, window picking, or launching an app.
- The stream and the pairing screen are kept out of screenshots.

## 0.1.0

First release. An unofficial Android client for [Sill](https://getsill.app) on the Mac.

- Finds Macs running Sill on the same Wi-Fi; pairs with the 12-digit code the Mac shows, or by
  scanning the Mac's pairing QR code with the phone's camera.
- Streams the Mac's Desktop or any one window, picked from a list with live thumbnails, and opens
  the Mac's apps.
- Tap to click, drag to scroll (with momentum), hold then move to drag, hold or two-finger tap to
  right-click, pinch to zoom the picture on the phone.
- Draw mode: one finger presses and drags the mouse button, for drawing apps.
- Software keyboard with a key row (esc, tab, ⌘ ⌃ ⌥ ⇧, arrows, Spotlight); hardware keyboards.
- Away from home through Tailscale or another VPN, with Remote Access on the Mac.
- Everything between phone and Mac is TLS 1.3, both ends pinned; the phone's key lives in Android
  Keystore.
