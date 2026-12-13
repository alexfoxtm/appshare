# `status-text`

**Checks:** the Mac status menu's words (`StatusText`). Idle on the network is one status line,
“No Device Connected”, with no paragraph under it (`isStatusLine`), so the menu shows it as an ordinary
disabled item; the name devices find this Mac by is on that line's help tag, never a default paragraph.
Starting and registering are a line too, with no help tag. Idle without Accessibility keeps the line and its
actionable warning. A connected device, a stream (its source and device rows with their numbers), the
off-console view, Screen Recording off, network failures and waits, the test pattern and a startup error
keep the card with their explanation, and so does a device still connected while the network starts again (a header alone, its row under it).

**Compiles:** `Sources/SillMenuBar/StatusText.swift` and `StatusGlyph.swift` with the host status types they
read and StreamProtocol, listed in `module.txt`; `main.swift` stands in for the app's display name.

How AppKit draws the line and the card (font, inset, light and dark, the open menu changing between them)
was checked in a scratch fixture rendering the real menu, not here.
