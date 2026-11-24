# `scoped-window-switch`

**Checks:** Same-connection switching for a paired scoped viewer. The catalog policy
tests visibility changes without Accessibility, retained IDs, stable order changes,
explicit selection, history, and same-launch listability. The wire and publication
checks hold opt-in, scope rotation, refusal of stale requests, and delivery to the
same recipient. Rollback checks also exercise title drift, microphone admission,
and the preflight decisions for a live replacement.

**Compiles:** `CatalogWindows.swift`, `ScopedPublication.swift`, `WindowPickerBroker.swift`, and the production
hello, input, source, list and request types in `Compatibility.swift` and `Switcher.swift`.
