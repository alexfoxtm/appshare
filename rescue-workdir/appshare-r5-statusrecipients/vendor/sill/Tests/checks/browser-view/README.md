# `browser-view`

**Checks:** The browser view's wire (BrowserViewServer): its setting, which requests get the page or the stream and which are refused, the constant-time token match, which peers count as local, the SPS fields, codec string and hvcC (byte for byte against VideoToolbox's own for a 1366×768 and a 1920×1080 stream), the init and media segments' boxes and data offset, NAL length rewriting and malformed access units, the gap-free per-browser timeline, the per-browser keyframe pacing, the release recheck that drops a frame queued before the lock or a scoped share, and the record framing.

**Compiles:** `Sources/SillHost/BrowserViewWire.swift`, `Sources/StreamProtocol/StreamMessage.swift` and `main.swift` together with `swiftc`.
