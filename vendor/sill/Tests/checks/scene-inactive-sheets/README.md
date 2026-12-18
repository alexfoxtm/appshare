# `scene-inactive-sheets`

**Checks:** issue #142: leaving `.active` for Control Center or Notification Center (an inactive scene that stays on screen) resets the Aa ruler, the thumbnail menu, latched modifiers and other cut-short gestures, but keeps the App Windows sheet, Update from your Mac and the inline PickerCardGrid picker up. A real `.background` still closes both sheets, the composer and the Terminal; a dismissed sheet still closes its picker or update; the inline ScopedWindowPicker follows the same background-only rule.

**Compiles:** `Tests/checks/scene-inactive-sheets/main.swift` alone; `iOSClient/StreamScreen.swift` and `iOSClient/PickerCardGrid.swift` are read as source text, not compiled or built.
