# `mac-dock`

**Checks:** AppShare's Mac Dock (kind 218, `WindowList.macDock`): the Mac's own Dock apps in both viewer
modes, one tap opening or bringing up that exact app. A device's request names nothing and an open names two
lowercase UUIDs, at most 256 bytes; any extra key (a path, a URL, a command) never reaches the Mac. A
catalog is version 1 with unique lowercase ids, at most 64 apps, a known order, cleaned names, and only valid
icons (a bad icon drops only itself). The host's catalogs (`MacDockOffers`) are one per session, bound to its
paired key and its viewer-mode selection, valid 120 s, replaced by the next, cleared by revocation; an open
resolves only a fresh id of the current catalog to the Mac's own verified entry, and opens are spaced 0.5 s per
key. The Dock's order (`MacDockLayout.items`) keeps application tiles with a file URL to an `.app`, sorted along
the Dock's axis (vertical for a side Dock), first place kept; the saved pinned apps (`savedApps`) read only
`tile-data`/`file-data`/`_CFURLString`. An App Windows open takes the picker's slot like a choose
(`WindowPickerBroker.grantDock`) and shares the app's first window, else a minimized one, else the app.

**Compiles:** `Sources/SillHost/MacDockOffers.swift`, `Sources/StreamProtocol/MacDock.swift`, and the window
picker's broker with the wire types it reads, listed in `module.txt`.

Synthetic fixtures only: no Dock, Accessibility or app is read, launched or activated. `MacDockReader` (the
live read) and `StreamCoordinator`'s open paths are exercised by the host build and the receipt's live
count-only probe.
