# `status-text`

**Checks:** the Mac status menu's words (`StatusText`). Idle on the network is the card with the header
“No Device Connected” and one guidance line, “Open AppShare on your iPhone or iPad to connect.”, which the
real `StatusCard` lays out one compact line high. A warning takes the guidance's place: idle without
Accessibility, a blocking firewall, a device waiting to pair and a busy encoder keep their actionable
warnings with no guidance under them. A connected device hides it, and starting or registering is a status
line with no paragraph at all. A connected device, a stream (its source and device rows with their numbers),
the off-console view, Screen Recording off, network failures and waits, the test pattern and a startup error
keep the card with their explanation, and so does a device still connected while the network starts again (a
header alone, its row under it). The menu panel's Virtual Desktop detail reports a verified display only for a
live grant; a start still arming its capture says it is starting. A failed capture start is its own plain line in
the card, which it keeps even with nothing else to say, and never the virtual display's "streamed where it is" line.

**Compiles:** `Sources/SillMenuBar/StatusText.swift`, `VirtualDesktopPanelText.swift`, `StatusGlyph.swift` and `StatusCard.swift` with the host
status types they read and StreamProtocol, listed in `module.txt`; `main.swift` stands in for the app's
display name and measures the card with `NSHostingView`.

How AppKit draws the line and the card (font, inset, light and dark, the open menu changing between them)
was checked in a scratch fixture rendering the real menu, not here.
