# AppShare Settings on the Mac

[Mac docs](../README.md) · [User guide](../USAGE.md)

Open Settings from the Mac menu with **AppShare → Settings…**. A sidebar on the
left lists the nine tabs; the pane on the right shows the selected tab. Every
tab opens with one line saying what it is for.

The window is a fixed size on every tab and cannot be resized. Switching tabs
never changes its size. On a screen too short for it, the pane scrolls instead.
Extra rows live inside disclosure groups — open **Diagnostics**,
**Away from home**, or **Advanced** to see them.

## The nine tabs

- **General** — startup, updates, and this Mac. **Startup** has Launch at
  login. **This Mac** shows the device name nearby devices look for. The
  updates section checks for and installs new builds. **Diagnostics**
  (disclosure) shows where the app runs from and opens the log.
  **Quit AppShare** is at the bottom, with the version number.
- **Connection** — how devices find and connect to this Mac. **Remote
  Sign-In** verifies AppShare can reach Apple Screen Sharing for signing in to
  a locked Mac. **Network** opens Sharing settings and toggles a direct
  wireless connection. A **Firewall** section appears here only while the macOS
  firewall blocks devices, with the Terminal command that unblocks AppShare.
- **Sharing** — what paired devices can use on this Mac. **Clipboard** sharing
  (with an images option), **Terminal** access for paired devices,
  **Received Files** destination folder, a **Virtual Desktop** for one chosen
  device, and **Sudo** approval from a paired phone.
- **Audio** — microphones and sound for devices. **Microphone** turns on device
  microphones (needs the AppShare Microphone driver) and can make it the shared
  app's default input. **Sound** sends the shared app's audio to devices (beta).
- **Display** — video quality, virtual display, and capture. **Video
  Quality** sets the frame rate limit, quality, and resolution. **Away from
  home** (disclosure) keeps its own quality for slow connections. **Advanced**
  (disclosure) holds encoding speed, adaptive frame rate, and compact-device
  layout. **Virtual Display** streams from an invisible display so covered
  windows keep updating.
- **Devices** — devices paired with this Mac. Pairing requirements, the paired
  device list (remove, rename, allow files), and screen and lock behavior while
  devices are connected.
- **Permissions** — what macOS must allow for sharing. A three-step setup:
  Local Network, Screen Recording, and pairing your device — plus optional
  Accessibility, paste, and iTerm2 automation rows.
- **AppShare Network** — AppShare Network and remote access. Sign in with the
  same Tailscale account as your viewers, manage remote access, and see a
  staged Galaxy update.
- **iPhone & iPad** — AppShare on iPhone and iPad. Pick a connected Apple
  device, enable **Install and refresh AppShare from this Mac**, and use
  **Refresh Now** to install the viewer with update support.

If an older guide names a **Streaming** or **Virtual Display** tab, open
**Display** instead — those rows live there now.

## Where to find the common things

- **Pair a device:** **Devices** → **Pair Device…** (or **Permissions**, step 3).
  Then scan the QR from the viewer, or enter the displayed code.
- **Clipboard sharing and its allow step:** **Sharing** → **Clipboard** →
  **Share clipboard with devices**. If macOS limits clipboard reads while it is
  on, the same section explains why and offers an allow button. The related
  system row is **Permissions** → **Paste from Other Apps**.
- **Microphone:** **Audio** → **Microphone** → **Use device microphones**.
  Install the AppShare Microphone driver first, then pick **AppShare
  Microphone** in the shared app.
- **Firewall unblock:** **Connection** → **Firewall**. Copy the shown Terminal
  command and run it yourself in Terminal (it needs an administrator).
  AppShare never runs it for you. If the macOS firewall is set to block all
  incoming connections, the section points to where to turn that off instead.
