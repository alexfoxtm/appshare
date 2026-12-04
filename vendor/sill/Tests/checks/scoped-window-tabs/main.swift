import Foundation

func window(_ id: UInt32, _ title: String) -> WindowInfo {
    WindowInfo(id: id, title: title, appName: "App", bundleID: "example.app", width: 100, height: 100)
}

let first = window(42, "First")
let untitled = window(41, " ")
let new = window(43, "New")
let initial = ScopedWindowTabs(windows: [first, untitled], active: .window(41), available: true).tabs
let switched = ScopedWindowTabs(windows: [untitled, first], active: .window(42), available: true).tabs
let afterFollow = ScopedWindowTabs(windows: [untitled, new], active: .window(43), available: true).tabs

let unsafe = window(44, "\u{202E}\u{0000}" + String(repeating: "Q", count: 300))
let sanitized = ScopedWindowTabs(windows: [unsafe, first], active: .window(42), available: true).tabs.last?.title
let scope = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
let next = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
func isPending(windows: [WindowInfo], active: StreamSource = .window(41), nextScope: String? = scope,
               failed: Bool = false) -> Bool {
    var list = WindowList(macName: "Mac", windows: windows, active: active)
    list.scopedWindowSwitchFailed = failed
    return ScopedWindowSwitch.isPending(target: 42, scope: scope, nextScope: nextScope, list: list)
}

let checks = [
    ("tab label strips controls and respects the title cap",
     sanitized == String(repeating: "Q", count: WindowPickerState.maxTitle - 1) + "…"),
    ("pending target remains when present and inactive", isPending(windows: [first, untitled])),
    ("pending target clears when removed or active",
     !isPending(windows: [untitled]) && !isPending(windows: [first, untitled], active: .window(42))),
    ("pending target clears on scope change or host failure",
     !isPending(windows: [first, untitled], nextScope: next)
        && !isPending(windows: [first, untitled], nextScope: nil)
        && !isPending(windows: [first, untitled], failed: true)),
    ("id order stays stable across a host reorder and selection change", initial.map(\.id) == [41, 42]
        && switched.map(\.id) == [41, 42] && switched.filter(\.selected).map(\.id) == [42]),
    ("blank title and selection", initial.first?.title == "Untitled Window" && initial.filter(\.selected).map(\.id) == [41]),
    ("sibling changes and auto-follow", afterFollow.map(\.id) == [41, 43] && afterFollow.filter(\.selected).map(\.id) == [43]),
    ("one remaining window still has a selected preview", ScopedWindowTabs(windows: [new], active: .window(43), available: true).tabs.filter(\.selected).map(\.id) == [43]),
    ("no switch scope", ScopedWindowTabs(windows: [untitled, new], active: .window(43), available: false).tabs.isEmpty),
    ("whole-host source", ScopedWindowTabs(windows: [untitled, new], active: .desktop, available: true).tabs.isEmpty),
]
for (name, passed) in checks where !passed { print("FAIL: \(name)") }
guard checks.allSatisfy({ $0.1 }) else { exit(1) }
print("\(checks.count) scoped window tab checks passed.")
