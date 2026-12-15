# `mirror-spectator`

**Checks:** A second authenticated viewer watches the live Mirror picture as a
spectator without becoming its grant recipient. The spectator gets frames, parameter
sets and its own view-only list; never input, audio, clipboard, microphone, field
focus, menus, settings answers or a settings change. Mirror admission names the
spectator for the owner's live display and epoch only, and the owner's Mirror input
scope never moves to it. Arrival and leave leave the owner's grant unchanged; two
spectators are independent; revoke ends all of them.

**Compiles:** `SillHost/ScopedPublication.swift` and `StreamProtocol/StreamMessage.swift`.
