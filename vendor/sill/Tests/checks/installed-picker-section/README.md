# `installed-picker-section`

**Checks:** The installed section of a window list (`InstalledPickerSection.state`) from one
`InstalledOfferCatalog` offer: a ready `windowPicker` naming the installed catalog and the offer's
canonical nonzero lowercase UUID, with one `{id, app, title}` row per app, the display name in both
`app` and `title`, and no bundle id, path, pid or window number. A row whose id is not opaque, or
repeats one, is left out, and so is a non-opaque offer id. An optional PNG by bundle id rides a row
as `iconPNG` only when `WindowPickerIcon.encode` accepts it; bad bytes are omitted, and the section
advertises the icon format only when a row carries one. A catalog with more apps than one offer may
carry is cut at `maxChoices × maxPages` rows, the catalog's first ones in its order.

**Mutants:** `run.sh --mutants` changes one behavior at a time in its own copy of the sources (one
folder per mutant under `.build/checks/installed-picker-section/mutants/`, never the file itself)
and requires this check to fail on every one.

**Compiles:** `Sources/SillHost/InstalledPickerSection.swift` with `InstalledOfferCatalog`,
`InstalledApps` and the StreamProtocol wire types it reads, listed in `module.txt`.

Synthetic fixture applications only: nothing is opened, launched, streamed or asked about a Space.
