# AppShare privacy

**The Mac owns the shared window.** It sends the approved window's picture and permitted controls over an encrypted connection to the paired viewer. Stopping a share revokes access. Clipboard sharing and live microphone forwarding are independent opt-ins.

**Finding a Mac.** Local discovery uses Bonjour on the same network. If you enable AppShare Network, the app runs its own Tailscale node. Sign-in happens in the system browser. Tailscale coordinates membership and connectivity for the account you select. A relay can carry encrypted traffic when a direct path is unavailable. The standalone VPN app has its own profile. Signing out removes this installation’s embedded account state; an offline sign-out may leave its former node listed by the network service.

**Pairing.** The Mac displays a time-limited pairing code or QR. The viewer checks the Mac’s key and stores its own identity in Android Keystore. When you choose Scan, the camera decodes the Mac’s code locally while the scanner is visible. The scanner does not save or upload frames. Enter the numbered code to pair without the camera. Forget a device to remove its saved pairing.

**Input.** The mobile keyboard handles composition and dictation according to your chosen keyboard provider. AppShare sends committed text to the approved target. Sharing the phone as a live Mac microphone is a separate operation that requires microphone permission, an active grant, and the matching Mac audio input. The phone stops recording when that session ends or the app backgrounds.

**Clipboard.** The Android viewer reads plain text for an explicit paste action. If you enable two-way sharing, text copied on the Mac can be written to your phone’s clipboard. Other apps with access to either system clipboard may then read its contents. Disable sharing to stop subsequent transfers.
