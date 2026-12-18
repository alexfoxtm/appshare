import Foundation

var passed = 0
var failed = 0
func check(_ condition: @autoclosure () -> Bool, _ label: String) {
    if condition() { passed += 1 } else { failed += 1; print("FAIL \(label)") }
}

let physical = [ViewerMirrorState.Display(id: "11111111-1111-4111-8111-111111111111", name: "Built-in"),
                ViewerMirrorState.Display(id: "22222222-2222-4222-8222-222222222222", name: "Studio Display")]
let current = physical[0].id
let match = ViewerModeRequest.matchingDisplay
let withMatch = physical + [ViewerMirrorState.Display(id: match, name: "Match this device",
                                                       role: ViewerMirrorState.Display.virtualRole)]

// Payloads emitted by the paired Home encoders in Android 358 and iOS 360.
let android = #"{"appVersion":"0.7.0","build":"358","protocol":1,"device":"SM-F976U","viewerModes":1,"singleWindow":2,"mirrorControlConsent":1}"#
let ios = #"{"viewerModes":1,"mirrorControlConsent":1,"protocol":1,"singleWindow":2,"build":"360","device":"iPhone","appVersion":"0.7.0"}"#
let v1 = android.replacingOccurrences(of: #""singleWindow":2"#, with: #""singleWindow":1"#)
let unmarked = v1.replacingOccurrences(of: #","mirrorControlConsent":1"#, with: "")
let terminal = unmarked.replacingOccurrences(of: #""singleWindow":1"#, with: #""terminalConsent":1"#)
let extra = android.replacingOccurrences(of: "}", with: #","matchDisplay":1}"#)
let unknownMarker = android.replacingOccurrences(of: #""singleWindow":2"#, with: #""singleWindow":3"#)

func choices(_ json: String) -> [ViewerMirrorState.Display]? {
    let bytes = Data(json.utf8)
    guard TerminalHello.judge(bytes) != .invalid, let hello = Wire.decode(Hello.self, from: bytes) else { return nil }
    return MatchDisplay.choices(physical, current: current,
                                mirrorControlConsent: hello.isExactMirrorControlHome || hello.isExactMirrorControlHomeV2,
                                canMatch: true)
}

check(choices(android) == withMatch, "Android 358 gets Match after the physical displays in order")
check(choices(ios) == withMatch, "iOS 360 gets Match")
check(choices(v1) == withMatch, "exact marked singleWindow 1 gets Match")
check(choices(unmarked) == physical, "an unmarked viewer keeps only its physical displays")
check(TerminalHello.judge(Data(terminal.utf8)) == .valid && choices(terminal) == physical,
      "the dedicated Terminal Hello does not qualify")
check(TerminalHello.judge(Data(extra.utf8)) == .invalid, "a marked Hello with an extra matchDisplay key is refused")
check(TerminalHello.judge(Data(unknownMarker.utf8)) == .invalid, "a marked Hello with an unknown singleWindow marker is refused")
check(MatchDisplay.choices(physical, current: current, mirrorControlConsent: true, canMatch: false) == physical,
      "host admission still applies")
check(MatchDisplay.choices(physical, current: match, mirrorControlConsent: true, canMatch: true) == physical,
      "the current display is never offered again")
check(MatchDisplay.choices(withMatch, current: current, mirrorControlConsent: true, canMatch: true) == withMatch,
      "a list already containing Match stays unchanged")
check(MatchDisplay.choices(withMatch, current: match, mirrorControlConsent: false, canMatch: false) == withMatch,
      "losing eligibility leaves the live display and physical exits listed")
let full = (0..<32).map {
    ViewerMirrorState.Display(id: String(format: "%08d-0000-4000-8000-000000000000", $0), name: "Display \($0)")
}
check(MatchDisplay.choices(full, current: full[0].id, mirrorControlConsent: true, canMatch: true) == full,
      "Match never displaces a physical display at the 32-display limit")

let coordinator = try String(contentsOfFile: "Sources/SillHost/StreamCoordinator.swift", encoding: .utf8)
    .split(whereSeparator: \.isWhitespace).joined(separator: " ")
check(coordinator.contains("MatchDisplay.choices(capture.displays, current: capture.displayUUID, mirrorControlConsent: session.mirrorControlConsent, canMatch: mayMatchDisplay(id))"),
      "the picker uses the negotiated session flag")
check(coordinator.contains("matchingDisplays[id] == nil, (request.w == nil || request.h == nil || !session.mirrorControlConsent || !mayMatchDisplay(id)) { session.rejected(request) publishPicker(id) return }"),
      "only a fresh Match needs the marked session, size and admission before switching")
check(coordinator.contains("guard let w = request.w, let h = request.h, viewerModes[id]?.mirrorControlConsent == true, mayMatchDisplay(id),"),
      "creation rechecks the current session after capture qualification")

print("Match display: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }
