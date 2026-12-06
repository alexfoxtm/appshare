# `scoped-popup`

**Checks:** A deep Electron tree still yields the control under the point (`findActionable`'s budget: depth 63, 300 nodes, a spent clock stops, the smaller frame wins, the window root does not). A protected or foreign branch is not searched and does not hide a later sibling. A pointer click is refused unless the grant, trust, secure input, event access, launch, frontmost app, focused window, strict frame, cover, owner, protection, window and target all hold; occlusion, a foreign hit and protected content each refuse, and an earlier failure wins. Web popup, menu, radio-menu and radio controls take the pointer path; a popup left collapsed is a no-op; a native control and an ordinary button do not. The host walk and the share's window id call those rules. A tap on a native table or outline row (a sidebar, a message list) that nothing on its hit path takes as a press selects the nearest row in its parent table or outline; web content, a pane, an empty table area, a toolbar and a row under any other parent select nothing. The container's read-back decides: exactly the row accepts the tap, another selection refuses it, and without a read-back only a successful write accepts it.

**Compiles:** `ScopedPopupClick.swift`, `ScopedWheelScroll.swift`, `CatalogWindows.swift`, `ScopedWheelPoster.swift`, and `ScopedPanelPointer.swift` from `Sources/SillHost`.

A synthetic untitled agent-window grant exercises panel pointer admission without posting
system input. The same fixture checks that a regular background owner, a cover, a
foreign hit and protected content still refuse, and that the catalog requires a bundle
identifier for an untitled window. It exercises agent flag parsing, unique geometry
matching, final dispatch refusals, right clicks, vertical scroll, and cursor placement
and restoration with synthetic readbacks.
