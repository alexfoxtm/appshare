# `match-display`

**Checks:** The Match stop is offered only to a viewer that can use it. A viewer proves it by
sending `Hello.matchDisplay` 1, which promises that its kind 216 Mirror request names
`ViewerModeRequest.matchingDisplay` with the pane's width and height (`w`/`h`, each 1...16384
points). An older client sends neither, so it keeps every physical display and is never shown a
stop whose request the Mac must refuse; a host that cannot make the display offers nothing even
to a current client. The stop goes after the physical ones, in order, never twice (a live Match is
the current display), and the list keeps its bound. The Hello marker is additive: a Hello without
it is the older client, one with it decodes and re-encodes, and a value this host does not know is
not support. The coordinator reads the marker, gates both the offer and a fresh Match on it,
clears it on disconnect and revocation, and binds it to the connection so a reused identifier is
not support; a live Match is left by another display's request or Stop without reading it.

**Compiles:** `Sources/StreamProtocol/Switcher.swift`, `ScopedDivider.swift`, `StreamMessage.swift`
and `Compatibility.swift`, then reads `Sources/SillHost/StreamCoordinator.swift` as text.
