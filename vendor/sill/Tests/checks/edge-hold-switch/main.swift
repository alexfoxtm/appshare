// iOSClient/EdgeHoldSwitch.swift on its own: a press-and-hold on the left or right edge of the
// Apple window-mode stage steps to the adjacent approved window, and the lift does not click.
//   swiftc -O iOSClient/EdgeHoldSwitch.swift Tests/checks/edge-hold-switch/main.swift -o check && ./check
import CoreGraphics
import Foundation

var fails = 0, passes = 0
func check(_ ok: Bool, _ name: String) {
    if ok { passes += 1; print("ok   \(name)") } else { fails += 1; print("FAIL \(name)") }
}

let stage = EdgeHoldSwitch.Stage(width: 400, height: 300)
let ids: [UInt32] = [10, 20, 30]
func context(mode: Bool = true, selected: UInt32? = 20, order: [UInt32] = ids) -> EdgeHoldSwitch.Context {
    EdgeHoldSwitch.Context(windowMode: mode, ids: order, selected: selected)
}
func at(_ x: CGFloat, _ y: CGFloat = 150) -> CGPoint { CGPoint(x: x, y: y) }

check(EdgeHoldSwitch.band == 36, "the edge is 36 pt")
check(EdgeHoldSwitch.side(of: at(0), in: stage) == .left, "the left edge")
check(EdgeHoldSwitch.side(of: at(36), in: stage) == .left, "the left band is inclusive")
check(EdgeHoldSwitch.side(of: at(36.1), in: stage) == nil, "just inside the left band is the picture")
check(EdgeHoldSwitch.side(of: at(400), in: stage) == .right, "the right edge")
check(EdgeHoldSwitch.side(of: at(364), in: stage) == .right, "the right band is inclusive")
check(EdgeHoldSwitch.side(of: at(363.9), in: stage) == nil, "just inside the right band is the picture")
check(EdgeHoldSwitch.side(of: at(200), in: stage) == nil, "the middle is not an edge")
check(EdgeHoldSwitch.side(of: at(-1), in: stage) == nil, "outside the left")
check(EdgeHoldSwitch.side(of: at(401), in: stage) == nil, "outside the right")
check(EdgeHoldSwitch.side(of: at(10, -1), in: stage) == nil, "above the stage")
check(EdgeHoldSwitch.side(of: at(10, 301), in: stage) == nil, "below the stage")
check(EdgeHoldSwitch.side(of: at(0), in: EdgeHoldSwitch.Stage(width: 72, height: 300)) == nil,
      "a stage whose edges would meet has none")
check(EdgeHoldSwitch.side(of: at(0), in: EdgeHoldSwitch.Stage(width: 400, height: 0)) == nil, "no height, no edge")

let left = EdgeHoldSwitch.decide(point: at(10), stage: stage, context: context())
let right = EdgeHoldSwitch.decide(point: at(380), stage: stage, context: context())
check(left == EdgeHoldSwitch.Decision(switchTo: 10, clickOnRelease: false), "left hold opens the previous window and does not click: \(String(describing: left))")
check(right == EdgeHoldSwitch.Decision(switchTo: 30, clickOnRelease: false), "right hold opens the next window and does not click: \(String(describing: right))")
check(EdgeHoldSwitch.decide(point: at(10), stage: stage, context: context(selected: 10)) == nil, "the first window's left edge has no neighbour")
check(EdgeHoldSwitch.decide(point: at(380), stage: stage, context: context(selected: 30)) == nil, "the last window's right edge has no neighbour")
check(EdgeHoldSwitch.decide(point: at(200), stage: stage, context: context()) == nil, "a hold in the picture does not switch")
check(EdgeHoldSwitch.decide(point: at(10), stage: stage, context: context(mode: false)) == nil, "outside window mode a hold does not switch")
check(EdgeHoldSwitch.decide(point: at(10), stage: stage, context: context(selected: nil)) == nil, "no selected window")
check(EdgeHoldSwitch.decide(point: at(10), stage: stage, context: context(selected: 99)) == nil, "a selected window that is not approved")
check(EdgeHoldSwitch.decide(point: at(10), stage: stage, context: context(order: [])) == nil, "no approved windows")
check(EdgeHoldSwitch.decide(point: at(8), stage: stage, context: context(selected: 10, order: [30, 10, 20]))?.switchTo == 30,
      "the neighbour is the previous tab in the order given, not the numeric id")
check(EdgeHoldSwitch.decide(point: at(390), stage: stage, context: context(selected: 10, order: [30, 10, 20]))?.switchTo == 20,
      "the right edge is the next tab in the order given")

func finger(at point: CGPoint, mode: Bool = true, selected: UInt32? = 20) -> EdgeHoldSwitch.Finger {
    var finger = EdgeHoldSwitch.Finger()
    _ = finger.began(point: point, stage: stage, context: context(mode: mode, selected: selected))
    return finger
}

do {
    var finger = EdgeHoldSwitch.Finger()
    let opened = finger.began(point: at(4), stage: stage, context: context())
    check(opened == 10 && finger.blocksPan, "the hold opens the previous window and blocks a pan")
    check(!finger.tapShouldClick(), "the lift does not click")
    check(finger.blocksPan && finger.tapShouldClick(), "that lift is spent once, and the pan stays blocked")
    finger.expireRelease(generation: finger.generation)
    check(!finger.blocksPan && finger.tapShouldClick(), "the next turn pans and clicks again")
}

do {
    var finger = finger(at: at(200))
    check(finger.began(point: at(200), stage: stage, context: context()) == nil, "a picture hold switches nothing")
    check(finger.tapShouldClick() && !finger.blocksPan, "a picture hold still clicks and still pans")
}

do {
    var finger = EdgeHoldSwitch.Finger()
    _ = finger.began(point: at(4), stage: stage, context: context())
    let stale = finger.generation
    let again = finger.began(point: at(390), stage: stage, context: context(selected: 20))
    check(again == 30, "the next hold opens the other neighbour")
    finger.expireRelease(generation: stale)
    check(!finger.tapShouldClick() && finger.blocksPan, "an older lift does not clear the hold that replaced it")
    finger.expireRelease(generation: finger.generation)
    check(finger.tapShouldClick() && !finger.blocksPan, "its own lift does")
}

do {
    var finger = finger(at: at(4), mode: false)
    check(finger.tapShouldClick() && !finger.blocksPan, "desktop mode still clicks")
}

let overlay = try String(contentsOfFile: "iOSClient/InputOverlay.swift", encoding: .utf8)
let screen = try String(contentsOfFile: "iOSClient/StreamScreen.swift", encoding: .utf8)
let press = overlay.components(separatedBy: "private func handleLongPress(").dropFirst().first?
    .components(separatedBy: "case .changed:").first ?? ""
if let hold = press.range(of: "recognizeEdgeHold(at: point)"),
   let click = press.range(of: "secondaryClick(at: point)"),
   let scoped = press.range(of: "if scopedWindow || !TouchHold.enabled"),
   let takers = press.range(of: "keyboardProxy?.policy.takers") {
    let between = press[hold.upperBound..<click.lowerBound]
    check(between.contains("return") && hold.lowerBound < scoped.lowerBound && scoped.lowerBound < click.lowerBound
            && click.lowerBound < takers.lowerBound,
          "an edge hold returns before the scoped right-click, and that click stays ahead of the keyboard guard")
} else {
    check(false, "the edge hold and the scoped right-click are both in the long press")
}
let tap = overlay.components(separatedBy: "func handleTap(").dropFirst().first?
    .components(separatedBy: "private func tap(at").first ?? ""
if let gate = tap.range(of: "edgeHold.tapShouldClick()"), let send = tap.range(of: "tap(at:") {
    check(gate.lowerBound < send.lowerBound, "the lift is judged before a tap clicks")
} else {
    check(false, "the tap asks the edge hold before it clicks")
}
let pan = overlay.components(separatedBy: "func handlePan(").dropFirst().first?
    .components(separatedBy: "guard !strokes.silent").first ?? ""
check(pan.contains("edgeHold.blocksPan"), "an edge hold does not also pan")
check(screen.contains("onEdgeHoldSwitch: { client.selectScopedWindow($0) }"), "the stage opens the adjacent approved window")
let offer = screen.components(separatedBy: "edgeHoldContext:").dropFirst().first?
    .components(separatedBy: "onEdgeHoldSwitch:").first ?? ""
check(offer.contains("client.canSwitchScopedWindow") && offer.contains("windowMode: true"),
      "only a window-mode session with another approved window is offered")
check(screen.contains("client.scopedThumbnails[tab.id] ?? client.thumbnails[tab.id]"),
      "the in-stream tab thumbnails stay")

if fails > 0 {
    print("edge-hold-switch: \(passes) passed, \(fails) failed")
    exit(1)
}
print("edge-hold-switch: \(passes) checks passed")
