# `exact-offer-installed-page`

**Checks:** The live exact offer's installed page (`InstalledPickerSection.state`) from one fixture
`InstalledOfferCatalog`: a ready `windowPicker` naming the installed catalog and the offer's
canonical nonzero lowercase UUID, with one `{id, app, title}` row per app and no bundle id, path, pid
or window number. `StreamCoordinator.swift` is read as text for its wiring: a kind 202 catalog ask is
parsed in the single-window v2 branch, its `.catalog` case publishes the installed page on the asking
connection's window list and returns before the exact-window choice, and the running-window picker
is never relabelled as the installed catalog.

**Compiles:** `Sources/SillHost/InstalledPickerSection.swift` with `InstalledOfferCatalog`,
`InstalledApps` and the StreamProtocol wire types it reads, listed in `module.txt`.

Synthetic fixture applications only: nothing is opened, launched, streamed or asked about a Space.
