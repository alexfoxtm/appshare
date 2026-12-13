// HiddenWindowMarker on its own. The capsule view stays behind HIDDEN_PILL_CHECK.
//   swiftc -O -D HIDDEN_PILL_CHECK iOSClient/HiddenWindowPill.swift Tests/checks/hidden-window-pill/main.swift
import Foundation

var fails = 0, passes = 0
func check(_ name: String, _ ok: Bool) {
    if ok { passes += 1; print("ok   \(name)") } else { fails += 1; print("FAIL \(name)") }
}

func quotedStatic(_ name: String, in text: String) -> String? {
    let needle = "static let \(name) = \""
    guard let range = text.range(of: needle) else { return nil }
    let rest = text[range.upperBound...]
    guard let end = rest.firstIndex(of: "\"") else { return nil }
    return String(rest[..<end])
}

let window = HiddenWindowMarker.windowKind
let minimized = HiddenWindowMarker.minimizedDetail
let offscreen = HiddenWindowMarker.offscreenDetail

check("a minimized window shows Hidden", HiddenWindowMarker.shows(kind: window, detail: minimized))
check("an off-screen window shows Hidden", HiddenWindowMarker.shows(kind: window, detail: offscreen))
check("an on-screen window stays unmarked", !HiddenWindowMarker.shows(kind: window, detail: nil))
check("an empty detail stays unmarked", !HiddenWindowMarker.shows(kind: window, detail: ""))
check("a hidden app stays unmarked", !HiddenWindowMarker.shows(kind: "app", detail: "Hidden"))
check("a minimized detail on an app row's kind stays unmarked", !HiddenWindowMarker.shows(kind: "app", detail: minimized))
check("a closed app stays unmarked", !HiddenWindowMarker.shows(kind: "reopen", detail: "Closed · Open & share"))
check("an installed app stays unmarked", !HiddenWindowMarker.shows(kind: "installed", detail: "Open & share"))
check("a missing kind stays unmarked", !HiddenWindowMarker.shows(kind: nil, detail: minimized))
check("the display string is not the wire detail", !HiddenWindowMarker.shows(kind: window, detail: "Minimized · Virtual Desktop"))
check("the off-screen display string is not the wire detail", !HiddenWindowMarker.shows(kind: window, detail: "Off-screen · Virtual Desktop"))
check("case does not match", !HiddenWindowMarker.shows(kind: window, detail: "minimized") && !HiddenWindowMarker.shows(kind: "Window", detail: offscreen))
check("the capsule's word is Hidden", HiddenWindowMarker.title == "Hidden")

let oneMinimized = [(kind: window, detail: minimized as String?)]
let oneOffscreen = [(kind: window, detail: offscreen as String?)]
let oneOnScreen = [(kind: window, detail: nil as String?)]
let two = [(kind: window, detail: minimized as String?), (kind: window, detail: nil as String?)]
let twoHidden = [(kind: window, detail: minimized as String?), (kind: window, detail: offscreen as String?)]

check("one minimized window on an app row shows Hidden", HiddenWindowMarker.shows(onAppWindows: oneMinimized))
check("one off-screen window on an app row shows Hidden", HiddenWindowMarker.shows(onAppWindows: oneOffscreen))
check("one on-screen window on an app row stays unmarked", !HiddenWindowMarker.shows(onAppWindows: oneOnScreen))
check("several windows stay a count", !HiddenWindowMarker.shows(onAppWindows: two))
check("two hidden windows stay a count", !HiddenWindowMarker.shows(onAppWindows: twoHidden))
check("an app with no window stays unmarked", !HiddenWindowMarker.shows(onAppWindows: []))
check("the same row answers the same way twice",
      HiddenWindowMarker.shows(kind: window, detail: minimized) == HiddenWindowMarker.shows(kind: window, detail: minimized))

let pill = try String(contentsOfFile: "iOSClient/HiddenWindowPill.swift", encoding: .utf8)
check("the capsule does not take the tap", pill.contains(".allowsHitTesting(false)"))
check("the capsule is the marker's word", pill.contains("Text(HiddenWindowMarker.title)"))
check("the file does not choose a window",
      !pill.contains("choose(") && !pill.contains("ScopedReveal") && !pill.contains("unminimize("))

let switcher = try String(contentsOfFile: "Sources/StreamProtocol/Switcher.swift", encoding: .utf8)
check("window kind matches the wire", quotedStatic("windowKind", in: switcher) == window)
check("minimized detail matches the wire", quotedStatic("minimizedDetail", in: switcher) == minimized)
check("off-screen detail matches the wire", quotedStatic("offscreenDetail", in: switcher) == offscreen)

print("\(passes) passed, \(fails) failed")
if fails != 0 { exit(1) }
