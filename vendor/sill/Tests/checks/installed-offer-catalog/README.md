# `installed-offer-catalog`

**Checks:** One exact-chooser offer's installed list: apps with a user interface get fresh opaque
ids, and Sill itself, helpers, services, background-only apps and agents are left out. A listed id
resolves to its app once; the same id again, another offer's id, an id whose bundle was removed or
replaced, and an id made twice all resolve to nothing. No app is launched, no window captured and no
input, Space or desktop touched.

**Compiles:** `Sources/SillHost/InstalledOfferCatalog.swift` with `Sources/SillHost/InstalledApps.swift`
(its list and bundle re-verification) and the fixture applications made in `main.swift`.
