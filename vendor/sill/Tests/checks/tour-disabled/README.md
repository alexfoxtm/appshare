# `tour-disabled`

**Checks:** The Settings About tour rows' source text: the disabled row uses `Palette.muted` and disables only itself; Take the Tour and What's New have separate availability so What's New is not disabled just because Take the Tour is; the footnote can give the one-sentence reason why a row is unavailable; the disabled hint gives VoiceOver that reason; StreamScreen keeps What's New available while the Mac is locked and passes the reason to the panel; Take the Tour, What's New and the live replay all consult their own availability while a file transfer still interrupts either.

**Compiles:** nothing from the app: `run.sh` compiles and runs `main.swift` (`swiftc`), which reads `iOSClient/HostSettingsPanel.swift`, `iOSClient/TourPolicy.swift` and `iOSClient/StreamScreen.swift` as text.
