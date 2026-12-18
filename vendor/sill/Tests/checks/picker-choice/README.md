# `picker-choice`

**Checks:** the local chooser's selection across a refresh (`Sources/SillMenuBar/ScopedShareWindow.swift`,
`SendFileWindow.swift`): a still-present choice survives a reordered list, while one that vanished is
cleared rather than handed to another device; only the first look preselects a sole viewer, and a
multi-device chooser starts unselected. Losing or deliberately changing a destination drops its
optional grants. Window menu text stays compact for unique windows; same-app windows that share a
title (including untitled ones) carry their own window number, which stays with the ID when the
catalog order reverses, and their size when known. The failure case also reads the two views to
confirm they use these rules. While a share, Mirror or Virtual Desktop is live, Share Window is
disabled and the chooser says a share is already running and how to stop it, whether it was live
when the chooser opened or started while it was open; a refusal never shows an earlier share's
note, and the button returns when the share ends.

**Mutants:** `run.sh --mutants` changes one behavior at a time in its own copy of the sources (one
folder per mutant under `.build/checks/picker-choice/mutants/`, never the file itself) and requires
this check to fail on every one: retention, dropped grants, compact and numbered window labels, the
two views' wiring, and Share Window's ready, warning and refusal rules.

**Compiles:** `PickerRetention`, `ScopedShareGrants`, `WindowChoiceLabels` and
`ScopedShareAvailability`, extracted verbatim from `Sources/SillMenuBar/ScopedShareWindow.swift`
(Foundation only, no views), with this check's `main.swift`.
