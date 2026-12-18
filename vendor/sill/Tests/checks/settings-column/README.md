# `settings-column`

**Checks:** `iOSClient/HostSettingsPanel.swift` as source text: the row frame, footnote, row divider, Away from home heading and version line use `AppShareDesign.Layout.gutter` as their leading inset with no hard-coded 14 pt left at those sites, while the Disconnect foot keeps its own 14 pt inset alongside the header.

**Compiles:** nothing: `run.sh` reads `iOSClient/HostSettingsPanel.swift` as text with Python.
