# `picker-choice`

**Checks:** the local chooser's selection across a refresh (`Sources/SillMenuBar/ScopedShareWindow.swift`,
`SendFileWindow.swift`): a still-present choice survives a reordered list, while one that vanished is
cleared rather than handed to another device; only the first look preselects a sole viewer, and a
multi-device chooser starts unselected. Losing or deliberately changing a destination drops its
optional grants. Window menu text stays compact for unique windows; same-app windows that share a
title (including untitled ones) carry their own window number, which stays with the ID when the
catalog order reverses, and their size when known. The failure case also reads the two views to
confirm they use these rules.

**Compiles:** `PickerRetention`, `ScopedShareGrants` and `WindowChoiceLabels`, extracted verbatim from
`Sources/SillMenuBar/ScopedShareWindow.swift` (Foundation only, no views), with this check's
`main.swift`.
