# `landscape-bar`

**Checks:** the landscape stream bar is one VoiceOver region named Toolbar (issue #132), matching issue 64's bar names. The region table has one case and a non-empty label as pinned. `StreamScreen.landscape` applies `regionLabel` to the `TopBar` before its transition, `regionLabel` uses `.accessibilityElement(children: .contain)` with `.accessibilityLabel(label)`, and the Menus button has no container label while the bar's buttons keep their own labels.

**Compiles:** `Tests/checks/landscape-bar/main.swift` alone; `iOSClient/StreamScreen.swift` is read as source text, not compiled or built.
