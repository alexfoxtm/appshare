# `installed-app-open`

**Checks:** A press on an installed row opens the app with `activates`, `createsNewApplicationInstance`
and `allowsRunningApplicationSubstitution` all false. An app whose bundle is already running is not
opened again or activated. A launch error is reported. Every look is injected; no app is launched,
no window is captured and no input, Space or desktop is touched.

**Compiles:** `Sources/SillHost/InstalledAppOpen.swift` with the fake opener in `main.swift`.
