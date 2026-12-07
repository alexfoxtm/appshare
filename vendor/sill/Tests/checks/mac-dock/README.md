# `mac-dock`

**Checks:** AppShare's Mac Dock (kind 218, `WindowList.macDock`): the Mac's own Dock apps in both viewer
modes, one tap opening or bringing up that exact app. A device's request names nothing and an open names two
lowercase UUIDs, and in Full Screen Mirror a third, the control grant it was tapped under, at most 256 bytes.
`choose` is accepted only on an open. `openCopy` names the copy offer and the copy, and an optional control grant.
A result may carry a copy list of 2 to 8 copies only when it opened nothing and has no note. A copy offer
(`MacDockOffers`) is one per session, held 60 s, used once, and survives a fresh catalog; it is bound and spaced
like a catalog and cleared with it. Labels (`MacDockCopyLabels`) number copies by launch, "Name" then "Name (2)".
A chosen copy is brought forward by pid (`chosen`); a single copy still opens by name where the picture is the
whole display. Any extra key (a path, a URL, a command) never reaches the Mac. A
catalog is version 1 with unique lowercase ids, at most 64 apps, a known order, cleaned names, and only valid
icons (a bad icon drops only itself). The host's catalogs (`MacDockOffers`) are one per session, bound to its
paired key and its viewer-mode selection, valid 120 s, replaced by the next, cleared by revocation; an open
resolves only a fresh id of the current catalog to the Mac's own verified entry, and opens are spaced 0.5 s per
key. The Dock's order (`MacDockLayout.items`) keeps application tiles with a file URL to an `.app`, sorted along
the Dock's axis (vertical for a side Dock), first place kept; the saved pinned apps (`savedApps`) read only
`tile-data`/`file-data`/`_CFURLString`. An App Windows open takes the picker's slot like a choose
(`WindowPickerBroker.grantDock`) and shares the app's first window, else a minimized one, else the app.
Before a tap acts: the Dock must still list its tile (`stillDocked`, by the path the Dock lists), the tile must
lead to the same bundle path, bundle id and installation (`isStill`), and the installation
(`MacDockInstallation`) is read from file metadata of real scratch bundles: rewritten in place at the same size,
another bundle moved in with the same id, contents and times, an Info.plist changed, removed, an executable
named outside `Contents/MacOS` or that is a folder. Icons are keyed by installation. In Full Screen Mirror
(`MacDockMirrorGate`) the tap's control grant must be the current one, the display connected, awake, the same
one and where it was, and in a picture that lists its processes only that same running copy, still that app and
still admitted, is brought forward; a closed or quit app is refused there, never launched. The last check before
each act (`MacDockActCheck`) reads the Dock first, then the app the listed tile leads to and the installation there,
after that read: unpinned with the bundle still installed, a pinned link redirected to another app, or replaced at
the same path (also while the Dock was being read), it refuses; a tile pinned through a link to the same app acts.

**Compiles:** `Sources/SillHost/MacDockOffers.swift`, `Sources/StreamProtocol/MacDock.swift`, and the window
picker's broker with the wire types it reads, listed in `module.txt`.

Synthetic fixtures and scratch bundles only: no Dock, Accessibility or app is read, launched or activated. `MacDockReader` (the
live read) and `StreamCoordinator`'s open paths are exercised by the host build and the receipt's live
count-only probe.
