import Foundation

var passed = 0
var failed = 0
func check(_ condition: @autoclosure () -> Bool, _ label: String) {
    if condition() { passed += 1 } else { failed += 1; print("FAIL \(label)") }
}

// MARK: The Hello marker and the stop it allows

let physical = [ViewerMirrorState.Display(id: "11111111-1111-4111-8111-111111111111", name: "Built-in"),
                ViewerMirrorState.Display(id: "22222222-2222-4222-8222-222222222222", name: "Studio Display")]
let current = physical[0].id

check(MatchDisplay.choices(physical, current: current, canMatch: true, viewerSendsSize: false) == physical,
      "an older client keeps every physical display and is offered no Match")
check(MatchDisplay.choices(physical, current: current, canMatch: false, viewerSendsSize: true) == physical,
      "a host that cannot make one offers no Match, even to a current client")
let withMatch = MatchDisplay.choices(physical, current: current, canMatch: true, viewerSendsSize: true)
check(withMatch.count == physical.count + 1 && Array(withMatch.prefix(physical.count)) == physical
        && withMatch.last?.id == ViewerModeRequest.matchingDisplay
        && withMatch.last?.name == MatchDisplay.name
        && withMatch.last?.isVirtual == true,
      "a current client is offered Match after every physical stop, in order")
check(MatchDisplay.choices(withMatch, current: ViewerModeRequest.matchingDisplay,
                           canMatch: true, viewerSendsSize: true) == withMatch,
      "the live Match is the current display, so it is never offered twice")
check(MatchDisplay.choices(withMatch, current: current, canMatch: true, viewerSendsSize: true) == withMatch,
      "a list that already carries Match is left alone")
let full = (0..<ViewerMirrorState.maxDisplays).map {
    ViewerMirrorState.Display(id: String(format: "%08d-0000-4000-8000-000000000000", $0), name: "Display \($0)")
}
check(MatchDisplay.choices(full, current: full[0].id, canMatch: true, viewerSendsSize: true).count
        == ViewerMirrorState.maxDisplays,
      "the display list keeps its bound")

let legacyHello = Wire.decode(Hello.self, from: Data(#"{"appVersion":"1.0","viewerModes":1}"#.utf8))
let matchHello = Wire.decode(Hello.self, from: Data(#"{"appVersion":"1.0","viewerModes":1,"matchDisplay":1}"#.utf8))
check(legacyHello != nil && legacyHello?.matchDisplay == nil,
      "a Hello without the marker is the older client")
check(matchHello?.matchDisplay == MatchDisplay.helloGeneration
        && matchHello.flatMap { Wire.decode(Hello.self, from: Wire.encode($0)) }?.matchDisplay
            == MatchDisplay.helloGeneration,
      "a Hello with the marker decodes and re-encodes")
check(Wire.decode(Hello.self, from: Data(#"{"matchDisplay":2}"#.utf8))?.matchDisplay == 2,
      "a marker this host does not know is not support")

// MARK: The coordinator wires the offer, the request and the exit

let coordinator = (try? String(contentsOfFile: "Sources/SillHost/StreamCoordinator.swift",
                               encoding: .utf8)) ?? ""
check(!coordinator.isEmpty, "the coordinator source is readable")
check(coordinator.contains("hello.matchDisplay == MatchDisplay.helloGeneration"),
      "the Hello marker is read")
check(coordinator.contains("viewerSendsSize: viewerSendsMatchSize(id)"),
      "the Match stop's offer is gated by the marker")
check(coordinator.contains("let h = request.h, mayMatchDisplay(id), viewerSendsMatchSize(id)"),
      "making a Match needs the host's ability and the marker")
check(coordinator.contains("!mayMatchDisplay(id) || !viewerSendsMatchSize(id)"),
      "a fresh Match request needs both too")
if let guardStart = coordinator.range(of: "if request.display == ViewerModeRequest.matchingDisplay, request.mode == .mirror,"),
   let live = coordinator.range(of: "matchingDisplays[id] == nil",
                                range: guardStart.lowerBound..<coordinator.endIndex),
   let marker = coordinator.range(of: "!viewerSendsMatchSize(id)",
                                  range: guardStart.lowerBound..<coordinator.endIndex) {
    check(live.lowerBound < marker.lowerBound, "a live Match is left without reading the marker")
} else {
    check(false, "the fresh Match request's guard is readable")
}
check(coordinator.components(separatedBy: "matchDisplayHellos[id] = nil").count >= 3,
      "disconnect and revocation forget the marker")
check(coordinator.contains("matchDisplayHellos[id] === connections[id]"),
      "the marker belongs to this connection, not a reused identifier")

print("Match display: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }
