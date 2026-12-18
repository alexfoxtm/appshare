# `tile-text`

**Checks:** `ConnectScreen.macTile` (iOSClient/ContentView.swift, #169): the Mac name and the route under it keep 14 and 12 pt on one line at ordinary text sizes, and at an accessibility text size take that size (a scalable text style, never a fixed size) and wrap (no line limit), so the whole Mac name shows on the Duo cover. The picture band stays 92 pt, the tile keeps the row's VoiceOver label, no text-size clamp is added, the phone approval sheet does not take the tile's change, and the file still parses.

**Compiles:** nothing: `tile-text.py` (Python) reads `iOSClient/ContentView.swift`, and `swiftc -parse` reads its syntax.
