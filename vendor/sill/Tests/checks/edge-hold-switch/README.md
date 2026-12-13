# `edge-hold-switch`

**Checks:** a press-and-hold on the left or right edge of the Apple window-mode stage. The left edge opens the previous approved window and the right edge the next, in the tab order it is given, with no wrap. The band is 36 pt and inclusive. A point in the picture, outside the stage, on a side with no neighbour, or outside window mode does not switch. The lift does not click, a later tap does, and the same finger does not pan. An older lift does not clear the hold that replaced it. The picture's long press still right-clicks only after the edge hold declines, and the stage calls `selectScopedWindow`.

**Compiles:** `iOSClient/EdgeHoldSwitch.swift`
