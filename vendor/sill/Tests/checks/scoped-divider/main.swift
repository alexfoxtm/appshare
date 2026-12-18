import CoreGraphics
import Foundation

func decode<T: Decodable>(_ type: T.Type, _ json: String) -> T? { try? JSONDecoder().decode(type, from: Data(json.utf8)) }
let token = UUID().uuidString.lowercased()
let strokeID = UUID().uuidString.lowercased()

// The wire, frozen: keys, labels, and what a host refuses.
let divider = ScopedDivider(token: token, x: 0.345, y: 0.0375, width: 0.01, height: 0.9625)
precondition(divider.isValid)
let listJSON = String(decoding: try! JSONEncoder().encode(divider), as: UTF8.self)
for key in ["\"token\"", "\"x\"", "\"y\"", "\"width\"", "\"height\""] { precondition(listJSON.contains(key)) }
precondition(decode(ScopedDivider.self, listJSON) == divider)
precondition(decode(ScopedDivider.self, "{\"token\":\"\(token)\",\"x\":0.1,\"y\":0,\"width\":0.01,\"height\":1,\"extra\":5}")?.isValid == true)
precondition(!ScopedDivider(token: token.uppercased(), x: 0.1, y: 0, width: 0.01, height: 1).isValid)
precondition(!ScopedDivider(token: "nope", x: 0.1, y: 0, width: 0.01, height: 1).isValid)
precondition(!ScopedDivider(token: token, x: 0.995, y: 0, width: 0.01, height: 1).isValid)
precondition(!ScopedDivider(token: token, x: 0.1, y: -0.01, width: 0.01, height: 1).isValid)
precondition(!ScopedDivider(token: token, x: 0.1, y: 0, width: 0, height: 1).isValid)
precondition(!ScopedDivider(token: token, x: 0.1, y: 0, width: 0.01, height: 0).isValid)
precondition(!ScopedDivider(token: token, x: .nan, y: 0, width: 0.01, height: 1).isValid)
precondition(divider.contains(x: 0.345, y: 0.5) && !divider.contains(x: 0.355, y: 0.5) && !divider.contains(x: 0.35, y: 1))
precondition(divider.contains(x: 0.345, y: 0.0375) && !divider.contains(x: 0.345, y: 0.0374))

let drag = ScopedDividerDrag(token: token, stroke: strokeID, phase: .move, x: 0.35, y: 0.04, delta: -0.05)
let dragJSON = String(decoding: try! JSONEncoder().encode(drag), as: UTF8.self)
precondition(dragJSON.contains("\"phase\":\"move\"") && dragJSON.contains("\"delta\"") && dragJSON.contains("\"stroke\""))
precondition(decode(ScopedDividerDrag.self, dragJSON) == drag && dragJSON.utf8.count <= ScopedDividerDrag.maxPayloadBytes)
for phase in ["begin", "move", "end", "cancel"] {
    precondition(decode(ScopedDividerDrag.self, "{\"token\":\"\(token)\",\"stroke\":\"\(strokeID)\",\"phase\":\"\(phase)\",\"x\":0.3,\"y\":0.1,\"delta\":0,\"z\":1}")?.phase.rawValue == phase)
}
precondition(decode(ScopedDividerDrag.self, "{\"token\":\"\(token)\",\"stroke\":\"\(strokeID)\",\"phase\":\"hold\",\"x\":0.3,\"y\":0.1,\"delta\":0}") == nil)
precondition(decode(ScopedDividerDrag.self, "{\"token\":\"\(token)\",\"stroke\":\"\(strokeID)\",\"phase\":\"move\",\"x\":0.3,\"y\":0.1}") == nil)
for bad in [ScopedDividerDrag(token: token.uppercased(), stroke: strokeID, phase: .move, x: 0.3, y: 0.1, delta: 0),
            ScopedDividerDrag(token: token, stroke: strokeID.uppercased(), phase: .move, x: 0.3, y: 0.1, delta: 0),
            ScopedDividerDrag(token: token, stroke: strokeID, phase: .move, x: 1, y: 0.1, delta: 0),
            ScopedDividerDrag(token: token, stroke: strokeID, phase: .move, x: 0.3, y: -0.01, delta: 0),
            ScopedDividerDrag(token: token, stroke: strokeID, phase: .move, x: 0.3, y: 1, delta: 0),
            ScopedDividerDrag(token: token, stroke: strokeID, phase: .move, x: 0.3, y: 0.1, delta: 1.01),
            ScopedDividerDrag(token: token, stroke: strokeID, phase: .move, x: 0.3, y: 0.1, delta: .infinity)] {
    precondition(!bad.isValid)
}
precondition(ScopedDividerDrag(token: token, stroke: strokeID, phase: .move, x: 0.3, y: 0.1, delta: 1).isValid)
precondition(ScopedDividerDrag(token: token, stroke: strokeID, phase: .move, x: 0.3, y: 0.1, delta: -1).isValid)

// The probe's divider: AXSplitter x 414…426 at value 420 in 254…420, the sidebar 420 wide from the window's edge.
let window = CGRect(x: 0, y: 0, width: 1200, height: 800)
let g = ScopedDividerRules.Geometry(window: window, divider: CGRect(x: 414, y: 30, width: 12, height: 770),
                                    grab: CGPoint(x: 420, y: 34), value: 420, minValue: 254, maxValue: 420,
                                    sidebar: CGRect(x: 0, y: 30, width: 420, height: 770))
precondition(ScopedDividerRules.verified(g))
func variant(_ change: (inout ScopedDividerRules.Geometry) -> Void) -> Bool { var v = g; change(&v); return ScopedDividerRules.verified(v) }
precondition(!variant { $0.divider.size.width = 40 })                          // not thin
precondition(!variant { $0.divider.origin.x = 405; $0.divider.size.width = 30 }) // too wide though the sidebar lines up
precondition(!variant { $0.divider.size.height = 200 })                        // not tall
precondition(!variant { $0.divider.origin.x = 1195 })                          // outside the window
precondition(!variant { $0.value = 500 })                                      // out of its range
precondition(!variant { $0.value = 421 })                                      // above its range's slack
precondition(!variant { $0.minValue = 421; $0.maxValue = 430 })               // below its range
precondition(!variant { $0.minValue = 420 })                                   // a range that cannot move
precondition(!variant { $0.minValue = -10 })                                   // a negative range
precondition(!variant { $0.grab = CGPoint(x: 430, y: 34) })                    // grab off the bar
precondition(!variant { $0.sidebar.size.width = 300 })                         // the sidebar is not that wide
precondition(!variant { $0.sidebar.origin.x = 120 })                           // not from the left edge
precondition(!variant { $0.sidebar.origin.x = 5; $0.sidebar.size.width = 415; $0.value = 415 }) // not from the left edge
precondition(!variant { $0.divider.origin.x = 420; $0.grab = CGPoint(x: 421, y: 34) }) // the sidebar stops short of the bar
precondition(!variant { $0.sidebar.size.height = 200 })                         // the sidebar is too short
precondition(!variant { $0.sidebar.origin.y = -5 })                             // the sidebar leaves the window
precondition(!variant { $0.sidebar.origin.x = -1; $0.sidebar.size.width = 425 }) // the sidebar's width does not match its value
precondition(!variant { $0.maxValue = .nan })
precondition(!variant { $0.maxValue = .infinity })
var outside = g
outside.divider = CGRect(x: 1190, y: 30, width: 20, height: 770)
outside.grab = CGPoint(x: 1195, y: 34)
outside.value = 1200; outside.minValue = 0; outside.maxValue = 1200
outside.sidebar = CGRect(x: 0, y: 30, width: 1200, height: 770)
precondition(!ScopedDividerRules.verified(outside))                             // the divider leaves the window
var slack = g
slack.divider.origin.x = 415
slack.sidebar.size.width = 421
precondition(ScopedDividerRules.verified(slack))                                // points of slack between value and bar
let n = ScopedDividerRules.normalized(g)
precondition(n.x == 0.345 && n.y == 0.0375 && n.width == 0.01 && n.height == 0.9625)
var jitter = g
jitter.divider.origin.x += 0.004
precondition(ScopedDividerRules.normalized(jitter).x == 0.345)
var shifted = g
shifted.window.origin = CGPoint(x: 100, y: 50)
shifted.divider.origin = CGPoint(x: 514, y: 80)
let shiftedN = ScopedDividerRules.normalized(shifted)
precondition(shiftedN.x == 0.345 && shiftedN.y == 0.0375)

// The pointer: horizontal, clamped to the divider's range from its value, and inside the window.
precondition(ScopedDividerRules.pointerX(delta: 0.1, geometry: g) == 420)       // already at its widest
precondition(ScopedDividerRules.pointerX(delta: -0.1, geometry: g) == 300)
precondition(ScopedDividerRules.pointerX(delta: -0.9, geometry: g) == 254)      // never past its narrowest
precondition(ScopedDividerRules.pointerX(delta: 1, geometry: g) == 420 && ScopedDividerRules.pointerX(delta: -1, geometry: g) == 254)
precondition(ScopedDividerRules.pointerX(delta: 1.5, geometry: g) == nil && ScopedDividerRules.pointerX(delta: .nan, geometry: g) == nil)
var edge = g; edge.minValue = 0; edge.value = 10; edge.divider.origin.x = 4; edge.grab.x = 10; edge.sidebar.size.width = 10
precondition(ScopedDividerRules.pointerX(delta: -0.5, geometry: edge) == 1)     // never off the window
var right = g
right.minValue = 0; right.maxValue = 1200; right.value = 1190
right.divider.origin.x = 1184; right.grab.x = 1190; right.sidebar.size.width = 1190
precondition(ScopedDividerRules.pointerX(delta: 0.5, geometry: right) == 1199)  // never off the window's right edge
let corridor = ScopedDividerRules.corridor(g)
precondition(corridor.minX == 252 && corridor.maxX == 422 && corridor.midY == 34)

// Strokes.
func step(_ phase: ScopedDividerDrag.Phase, _ delta: Double, stroke: String = strokeID, x: Double = 0.35, y: Double = 0.04,
          tok: String = token) -> ScopedDividerDrag {
    ScopedDividerDrag(token: tok, stroke: stroke, phase: phase, x: x, y: y, delta: delta)
}
let grab = g.grab
var s = ScopedDividerStroke()
// A tap, and a push against the limit, are never a click.
precondition(s.receive(step(.begin, 0.001), descriptor: divider, geometry: g, now: 0).isEmpty && s.active != nil)
precondition(s.receive(step(.move, 0.2), descriptor: divider, geometry: nil, now: 0.1).isEmpty)   // clamped at its widest
precondition(s.receive(step(.end, 0.3), descriptor: divider, geometry: nil, now: 0.2).isEmpty && s.active == nil)
precondition(s.receive(step(.begin, -0.001), descriptor: divider, geometry: g, now: 1).isEmpty)  // 1.2 pt: under the slop
precondition(s.receive(step(.end, -0.001), descriptor: divider, geometry: nil, now: 1.1).isEmpty && !s.pressed)
precondition(s.receive(step(.begin, -0.002), descriptor: divider, geometry: g, now: 1.5).count == 2)  // 2.4 pt: past the slop
_ = s.abort(restore: false)
var unpressed = ScopedDividerStroke()
_ = unpressed.receive(step(.begin, 0.001), descriptor: divider, geometry: g, now: 0)
precondition(unpressed.abort(restore: false).isEmpty && unpressed.active == nil)
// A drag: down at the grab point, then along the line, release where it is.
precondition(s.receive(step(.begin, -0.01), descriptor: divider, geometry: g, now: 2)
             == [.down(grab), .drag(CGPoint(x: 408, y: 34))] && s.pressed)
precondition(s.receive(step(.move, -0.01), descriptor: divider, geometry: nil, now: 2.05).isEmpty)  // nothing new
precondition(s.receive(step(.move, -0.05), descriptor: divider, geometry: nil, now: 2.1) == [.drag(CGPoint(x: 360, y: 34))])
precondition(s.receive(step(.move, -0.07, stroke: UUID().uuidString.lowercased()), descriptor: divider, geometry: nil, now: 2.15).isEmpty)
precondition(s.receive(step(.move, -0.06, x: 0.351), descriptor: divider, geometry: nil, now: 2.15).isEmpty)  // moved anchor
precondition(s.receive(step(.move, -0.07, y: 0.041), descriptor: divider, geometry: nil, now: 2.15).isEmpty)  // moved anchor
precondition(s.receive(step(.move, -0.06, tok: UUID().uuidString.lowercased()), descriptor: divider, geometry: nil, now: 2.15).isEmpty)
precondition(s.receive(step(.end, -0.5), descriptor: divider, geometry: nil, now: 2.2)
             == [.drag(CGPoint(x: 254, y: 34)), .up(CGPoint(x: 254, y: 34))] && s.active == nil)
// Cancel puts it back.
_ = s.receive(step(.begin, -0.02), descriptor: divider, geometry: g, now: 3)
precondition(s.receive(step(.cancel, -0.02), descriptor: divider, geometry: nil, now: 3.1) == [.drag(grab), .up(grab)] && s.active == nil)
var back = ScopedDividerStroke()
_ = back.receive(step(.begin, -0.02), descriptor: divider, geometry: g, now: 3.2)
_ = back.receive(step(.move, 0), descriptor: divider, geometry: nil, now: 3.3)
precondition(back.receive(step(.cancel, 0), descriptor: divider, geometry: nil, now: 3.4) == [.up(grab)] && back.active == nil)
// A late step is released where it is, never moved.
_ = s.receive(step(.begin, -0.02), descriptor: divider, geometry: g, now: 4)
precondition(!s.expired(now: 4.9) && s.expired(now: 5.2))
precondition(s.receive(step(.move, -0.1), descriptor: divider, geometry: nil, now: 5.2) == [.up(CGPoint(x: 396, y: 34))] && s.active == nil)
// A lost stroke's new begin releases the old one first; abort never restores.
_ = s.receive(step(.begin, -0.02), descriptor: divider, geometry: g, now: 6)
let other = UUID().uuidString.lowercased()
precondition(s.receive(step(.begin, -0.03, stroke: other), descriptor: divider, geometry: g, now: 6.1)
             == [.up(CGPoint(x: 396, y: 34)), .down(grab), .drag(CGPoint(x: 384, y: 34))])
precondition(s.abort(restore: false) == [.up(CGPoint(x: 384, y: 34))] && s.active == nil)
precondition(ScopedDividerStroke().expired(now: 100) == false)
_ = s.receive(step(.begin, -0.02), descriptor: divider, geometry: g, now: 10)
precondition(s.receive(step(.begin, -0.05), descriptor: divider, geometry: g, now: 10.1).isEmpty && s.active != nil)
precondition(s.abort(restore: false) == [.up(CGPoint(x: 396, y: 34))] && s.active == nil)
// Refused begins: an anchor outside the rectangle, no verified geometry, a stale token, a malformed step.
precondition(s.receive(step(.begin, -0.05, x: 0.36), descriptor: divider, geometry: g, now: 7).isEmpty && s.active == nil)
precondition(s.receive(step(.begin, -0.05, x: 0.344), descriptor: divider, geometry: g, now: 7).isEmpty && s.active == nil)
precondition(s.receive(step(.begin, -0.05, y: 0.0374), descriptor: divider, geometry: g, now: 7).isEmpty && s.active == nil)
let shorter = ScopedDivider(token: token, x: 0.345, y: 0.0375, width: 0.01, height: 0.5)
precondition(s.receive(step(.begin, -0.05, y: 0.6), descriptor: shorter, geometry: g, now: 7).isEmpty && s.active == nil)
let invalidDescriptor = ScopedDivider(token: token, x: 0.345, y: 0.0375, width: 0.01, height: 0)
precondition(s.receive(step(.begin, -0.05, x: 0.345, y: 0.0375), descriptor: invalidDescriptor, geometry: g, now: 7).isEmpty && s.active == nil)
var unverified = g; unverified.sidebar.size.width = 200
precondition(s.receive(step(.begin, -0.05), descriptor: divider, geometry: unverified, now: 7).isEmpty && s.active == nil)
precondition(s.receive(step(.begin, -0.05), descriptor: divider, geometry: nil, now: 7).isEmpty && s.active == nil)
precondition(s.receive(step(.begin, -0.05, tok: UUID().uuidString.lowercased()), descriptor: divider, geometry: g, now: 7).isEmpty && s.active == nil)
precondition(s.receive(step(.begin, .nan), descriptor: divider, geometry: g, now: 7).isEmpty && s.active == nil)
precondition(s.receive(step(.begin, -0.05), descriptor: nil, geometry: g, now: 7).isEmpty && s.active == nil)
// The edges of the half-open rectangle, up to numerical slack: its left edge is in, past its right edge is out.
precondition(s.receive(step(.begin, -0.05, x: 0.345), descriptor: divider, geometry: g, now: 8).count == 2)
_ = s.abort(restore: false)
precondition(s.receive(step(.begin, -0.05, x: 0.355 + 2e-6), descriptor: divider, geometry: g, now: 9).isEmpty && s.active == nil)
precondition(s.receive(step(.begin, -0.05, x: 0.355 + 5e-7), descriptor: divider, geometry: g, now: 9.1).count == 2)
_ = s.abort(restore: false)
// A stroke expires after thirty seconds even while its steps keep arriving, and when the clock goes back.
_ = s.receive(step(.begin, -0.02), descriptor: divider, geometry: g, now: 20)
for t in stride(from: 20.5, through: 49.5, by: 0.5) {
    _ = s.receive(step(.move, -0.02), descriptor: divider, geometry: nil, now: t)
}
precondition(!s.expired(now: 49.9) && s.expired(now: 50.1) && s.expired(now: 49.0))
_ = s.abort(restore: false)
// The live sink moves the Mac's pointer, then asks to hide it again. The ask is not the move.
var warpOrder: [String] = []
ScopedDividerPointer.warpThenRenew { warpOrder.append("warp") } renew: { warpOrder.append("renew") }
precondition(warpOrder == ["warp", "renew"])
print("scoped-divider: ok")
