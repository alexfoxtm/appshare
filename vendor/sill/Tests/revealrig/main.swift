// Tests/revealrig: ScopedRevealScroller against a disposable Chromium page (fixture.html) in a Chrome started with
// its own throwaway profile by run.sh. Never touches any other app. The page's title reports its input events and
// scroll offsets, so nothing of the page's text is read.
import AppKit
import ApplicationServices

let pid = pid_t(CommandLine.arguments[1])!
let app = AXUIElementCreateApplication(pid)
AXUIElementSetMessagingTimeout(app, 1)
var failures = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok   \(what)" : "FAIL \(what)"); if !ok { failures += 1 } }

func attr(_ e: AXUIElement, _ a: String) -> CFTypeRef? {
    var v: CFTypeRef?; return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil
}
func frame(_ e: AXUIElement) -> CGRect {
    var o = CGPoint.zero, s = CGSize.zero
    if let p = attr(e, kAXPositionAttribute) { AXValueGetValue(p as! AXValue, .cgPoint, &o) }
    if let z = attr(e, kAXSizeAttribute) { AXValueGetValue(z as! AXValue, .cgSize, &s) }
    return CGRect(origin: o, size: s)
}
func children(_ e: AXUIElement) -> [AXUIElement] { attr(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
func find(_ e: AXUIElement, _ match: (AXUIElement) -> Bool) -> AXUIElement? {
    if match(e) { return e }
    for c in children(e) { if let f = find(c, match) { return f } }
    return nil
}
func pump(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

guard let window = (attr(app, kAXWindowsAttribute) as? [AXUIElement])?.first(where: {
    (attr($0, kAXTitleAttribute) as? String)?.hasPrefix("Reveal Fixture") == true
}) else { print("FAIL no fixture window"); exit(1) }
let windowFrame = frame(window)

/// The page's report: input events, conversation and list offsets, the conversation's last offset.
func state() -> (events: Int, conv: Int, list: Int, max: Int) {
    let title = attr(window, kAXTitleAttribute) as? String ?? ""
    var out: [String: Int] = [:]
    for part in title.split(separator: " ") where part.contains("=") {
        let kv = part.split(separator: "="); out[String(kv[0])] = Int(kv[1])
    }
    return (out["e"] ?? -1, out["c"] ?? -1, out["l"] ?? -1, out["cmax"] ?? -1)
}

func region(_ subrole: String) -> AXUIElement {
    find(window) { attr($0, kAXSubroleAttribute) as? String == subrole }!
}

/// One stroke as the device sends it: `total` of the frame in `steps` deltas at 60 Hz, anchored at `point` (screen).
@MainActor
func stroke(at point: CGPoint, total: Double, steps: Int = 40, grant: @escaping () -> Bool = { true }) -> ScopedRevealScroller? {
    var hit: AXUIElement?
    guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success, let hit else { return nil }
    let access = ScopedAXAccess()
    guard let path = access.path(from: hit, through: window, pid: pid),
          let scroller = ScopedRevealScroller(path: path, window: window, pid: pid, anchorX: point.x, anchorY: point.y,
                                              windowFrame: windowFrame, access: access) else { return nil }
    for _ in 0..<steps {
        scroller.move(fraction: total / Double(steps), extent: windowFrame.height, allowsAction: grant)
        pump(1.0 / 60)
    }
    return scroller
}

@MainActor func runRig() -> Never {
    let conversation = region("AXLandmarkRegion")
    let sidebar = region("AXLandmarkComplementary")
    let convPoint = CGPoint(x: frame(conversation).midX, y: frame(conversation).midY)
    let listPoint = CGPoint(x: frame(sidebar).midX, y: frame(sidebar).maxY - 120)
    let front = NSWorkspace.shared.frontmostApplication?.processIdentifier

    // Focus in the composer (the fixture's own field), so a change of focus or selection would show.
    let composer = find(conversation) { attr($0, kAXRoleAttribute) as? String == kAXTextAreaRole as String }!
    AXUIElementSetAttributeValue(composer, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    pump(0.3)
    let focused = attr(app, kAXFocusedUIElementAttribute)
    let before = state()
    check(before.conv > 0 && before.conv < before.max, "the conversation starts mid-way (\(before.conv) of \(before.max))")

    // Finger up (content up): the conversation reveals what is below, and keeps going for the whole stroke.
    _ = stroke(at: convPoint, total: -0.6)
    pump(0.2)
    let down = state()
    let travel = 0.6 * windowFrame.height
    check(down.conv > before.conv, "finger up scrolls the conversation down (\(before.conv) → \(down.conv), finger \(Int(travel)) pt)")
    check(Double(down.conv - before.conv) <= travel + windowFrame.height, "it does not run far past the finger")
    check(down.list == before.list, "the sidebar did not move")

    // Finger down (content down): it reveals what is above.
    _ = stroke(at: convPoint, total: 0.6)
    pump(0.2)
    let up = state()
    check(up.conv < down.conv, "finger down scrolls the conversation up (\(down.conv) → \(up.conv))")

    // A short move stays under the threshold: nothing.
    _ = stroke(at: convPoint, total: -0.05, steps: 5)
    pump(0.2)
    check(state().conv == up.conv, "a move under the threshold reveals nothing")

    // Without the grant, nothing moves.
    _ = stroke(at: convPoint, total: -0.6, grant: { false })
    pump(0.2)
    check(state().conv == up.conv, "no grant, no reveal")

    // The sidebar's own scroller, from a stroke anchored in it.
    _ = stroke(at: listPoint, total: -0.5)
    pump(0.2)
    let listed = state()
    check(listed.list > up.list && listed.conv == up.conv, "the sidebar scrolls on its own (\(up.list) → \(listed.list))")

    // Up to the top and past it: the stroke ends that way, and says so; nothing jumps back.
    var top: ScopedRevealScroller?
    for _ in 0..<12 { top = stroke(at: convPoint, total: 0.9, steps: 30) }
    pump(0.2)
    // The page pads its scroller under the header (44 pt): no element lives there to reveal, so the first paragraph
    // is as far as reveals go, and the stroke says so rather than pretend.
    check(state().conv <= 44, "repeated strokes reach the first element (\(state().conv))")
    _ = top
    let atTop = state()
    _ = stroke(at: convPoint, total: 0.9, steps: 30)
    pump(0.2)
    check(state().conv == atTop.conv && state().events == atTop.events, "at the top nothing more happens")

    // A landmark with nothing out of view: no reveal, no fake success.
    let nav = region("AXLandmarkNavigation")
    let navPoint = CGPoint(x: frame(nav).midX, y: frame(nav).midY)
    let still = state()
    _ = stroke(at: navPoint, total: -0.6)
    pump(0.2)
    let after = state()
    check(after.conv == still.conv && after.list == still.list, "a region with nothing out of view moves nothing")

    // Never an input event, never a change of focus, never the frontmost app.
    check(after.events == before.events, "no input event reached the page (\(before.events) → \(after.events))")
    let focusedAfter = attr(app, kAXFocusedUIElementAttribute)
    check(focused != nil && focusedAfter != nil && CFEqual(focused, focusedAfter), "focus stayed in the composer")
    check(front == NSWorkspace.shared.frontmostApplication?.processIdentifier, "the frontmost app did not change")
    print(failures == 0 ? "revealrig: ok" : "revealrig: \(failures) failed")
    exit(failures == 0 ? 0 : 1)
}
MainActor.assumeIsolated { runRig() }
