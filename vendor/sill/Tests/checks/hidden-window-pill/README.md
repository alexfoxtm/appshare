# `hidden-window-pill`

**Checks:** the main list's Hidden capsule is for a window whose wire detail is Minimized or Off-screen. An on-screen window, a hidden app, a closed app, and a display string such as "Minimized · Virtual Desktop" stay unmarked. An app row shows it only when that app is exactly one such window. The capsule's words are Hidden, it does not take the tap, and the wire words match WindowPickerState.Choice.

**Compiles:** `iOSClient/HiddenWindowPill.swift` with `HIDDEN_PILL_CHECK`, so the marker only. The SwiftUI capsule is in that same file and is not part of this compile.
