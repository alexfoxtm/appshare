// Cross-viewer timeline fixture for AutoStreamPolicy.
//
// Compiled against the real Sources/SillHost/AutoStreamPolicy.swift, the real
// MirrorPressure.Reading and the real FramePacing.swift.
// It deliberately adds only behavior the auto-stream-policy check does not cover:
//   - several viewers driven on one interleaved timeline, compared with their solo runs;
//   - idle split between healthy seconds (the check only runs one idle block);
//   - idle during the post-pressure settle window (the check only idles after a fall and
//     then counts a single healthy run);
//   - a legacy rate across raise, fall, idle and recovery (the check only pressures it);
//   - the exact 19/20 fresh-evidence boundary of the Auto long edge after a toggle.
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print("\(ok ? "ok" : "FAIL") \(what)")
    if !ok { failures += 1 }
}
func eq<T: Equatable>(_ a: T, _ b: T, _ what: String) {
    check(a == b, "\(what): \(a)" + (a == b ? "" : " (want \(b))"))
}

typealias Policy = AutoStreamPolicy
typealias Caps = AutoStreamPolicy.Caps
typealias Reading = MirrorPressure.Reading

func run(_ state: inout Policy.State, _ reading: Reading, _ seconds: Int) {
    for _ in 0..<seconds { state.sample(reading) }
}

// MARK: several viewers on one interleaved timeline diverge and never affect each other

do {
    struct Event { let viewer: Int; let reading: Reading; let seconds: Int }
    // Viewer 0 and 1 leave both dimensions to Auto; viewer 2 keeps an explicit 120 fps and
    // leaves only the long edge to Auto.
    func opening() -> [Policy.State] {
        var a = Policy.State(), b = Policy.State(), c = Policy.State()
        a.request(longEdge: nil, fps: 60, autoFPS: true, remote: true)
        b.request(longEdge: nil, fps: 60, autoFPS: true, remote: true)
        c.request(longEdge: nil, fps: 120, autoFPS: false, remote: true)
        return [a, b, c]
    }
    func drive(_ events: [Event], from opening: [Policy.State]) -> [Policy.State] {
        var states = opening
        for event in events { run(&states[event.viewer], event.reading, event.seconds) }
        return states
    }
    let events = [
        Event(viewer: 0, reading: .healthy, seconds: 20),   // A raises the rate and the edge
        Event(viewer: 1, reading: .pressured, seconds: 20), // B falls
        Event(viewer: 2, reading: .idle, seconds: 20),      // C's Auto edge stays put
        Event(viewer: 0, reading: .idle, seconds: 40),      // A holds what it reached
        Event(viewer: 1, reading: .healthy, seconds: 40),   // B spends the window, then raises
        Event(viewer: 2, reading: .pressured, seconds: 3),  // C falls
        Event(viewer: 0, reading: .pressured, seconds: 3),  // A falls
        Event(viewer: 1, reading: .idle, seconds: 3),       // B holds
        Event(viewer: 2, reading: .healthy, seconds: 40),   // C spends the window, then raises
    ]
    let firstThree = drive(Array(events.prefix(3)), from: opening())
    eq(firstThree[0].caps, Caps(longEdge: 1920, fps: 60, autoLongEdge: true, autoFPS: true),
       "after twenty healthy seconds viewer A is at 1920 and 60")
    eq(firstThree[1].caps, Caps(longEdge: 1280, fps: 24, autoLongEdge: true, autoFPS: true),
       "in the same twenty seconds viewer B fell to 1280 and 24")
    eq(firstThree[2].caps, Caps(longEdge: 1280, fps: 120, autoLongEdge: true, autoFPS: false),
       "viewer C's idle moved nothing and its explicit 120 stayed")

    let together = drive(events, from: opening())
    eq(together[0].caps, Caps(longEdge: 1280, fps: 24, autoLongEdge: true, autoFPS: true),
       "the shared timeline ends with A fallen")
    eq(together[1].caps, Caps(longEdge: 1920, fps: 60, autoLongEdge: true, autoFPS: true),
       "the same timeline ends with B recovered")
    eq(together[2].caps, Caps(longEdge: 1920, fps: 120, autoLongEdge: true, autoFPS: false),
       "the same timeline ends with C's edge raised and its 120 untouched")
    for viewer in 0..<3 {
        let solo = drive(events.filter { $0.viewer == viewer }, from: opening())[viewer]
        eq(together[viewer], solo, "viewer \(viewer) ends where its own timeline alone ends")
    }
}

// MARK: idle between healthy seconds still breaks both streaks

do {
    var s = Policy.State()
    s.request(longEdge: nil, fps: 60, autoFPS: true, remote: true)
    for _ in 0..<50 {
        run(&s, .healthy, 7)
        run(&s, .idle, 1)
    }
    eq(s.caps, Caps(longEdge: 1280, fps: 30, autoLongEdge: true, autoFPS: true),
       "fifty rounds of seven healthy seconds split by idle never promote")
}

// MARK: idle does not spend the settle window

do {
    var s = Policy.State()
    s.request(longEdge: nil, fps: 60, autoFPS: true, remote: true)
    run(&s, .healthy, 20)
    run(&s, .pressured, 3)
    eq(s.caps, Caps(longEdge: 1280, fps: 24, autoLongEdge: true, autoFPS: true),
       "three pressured seconds after a raise fall to the floor")
    for _ in 0..<19 {
        run(&s, .healthy, 1)
        run(&s, .idle, 1)
    }
    run(&s, .healthy, 8)
    eq(s.caps.fps, 24, "nineteen healthy seconds split by idle have not spent the settle window")
    run(&s, .healthy, 1)
    eq(s.caps.fps, 30, "the next healthy second is the eighth after the window")
}

// MARK: a legacy rate is the viewer's through raise, fall, idle and recovery

do {
    var s = Policy.State()
    s.request(longEdge: nil, fps: 45, autoFPS: nil, remote: true)
    run(&s, .healthy, 20)
    eq(s.caps, Caps(longEdge: 1920, fps: 45, autoLongEdge: true, autoFPS: false),
       "a legacy rate stays while its Auto edge grows")
    run(&s, .pressured, 3)
    run(&s, .idle, 100)
    eq(s.caps, Caps(longEdge: 1280, fps: 45, autoLongEdge: true, autoFPS: false),
       "the legacy rate survives a fall and a long idle")
    run(&s, .healthy, 40)
    eq(s.caps, Caps(longEdge: 1920, fps: 45, autoLongEdge: true, autoFPS: false),
       "the Auto edge recovers under the legacy rate")
}

// MARK: an explicit dimension survives toggling the other one

do {
    var s = Policy.State()
    s.request(longEdge: 3840, fps: 120, autoFPS: true, remote: true)
    run(&s, .healthy, 20)
    run(&s, .pressured, 3)
    run(&s, .idle, 200)
    eq(s.caps, Caps(longEdge: 3840, fps: 24, autoLongEdge: false, autoFPS: true),
       "the explicit edge survives a fall and a long idle")
    s.request(longEdge: 3840, fps: 120, autoFPS: false, remote: true)
    eq(s.caps, Caps(longEdge: 3840, fps: 120, autoLongEdge: false, autoFPS: false),
       "turning Auto off publishes the viewer's own rate, not Auto's level")
}

// MARK: a toggle discards the streak and the level it interrupted

do {
    var s = Policy.State()
    s.request(longEdge: nil, fps: 60, autoFPS: true, remote: true)
    run(&s, .healthy, 20)
    eq(s.caps.longEdge, 1920, "twenty healthy seconds raised the edge")
    s.request(longEdge: 2560, fps: 60, autoFPS: true, remote: true)
    eq(s.caps.longEdge, 2560, "the edge is explicit")
    run(&s, .healthy, 1)
    s.request(longEdge: nil, fps: 60, autoFPS: true, remote: true)
    eq(s.caps.longEdge, 1280, "re-enabling Auto starts the edge over at 1280")
    run(&s, .healthy, 19)
    eq(s.caps.longEdge, 1280, "the nineteen seconds before the toggle do not count after it")
    run(&s, .healthy, 1)
    eq(s.caps.longEdge, 1920, "the twentieth fresh healthy second raises the edge")

    var t = Policy.State()
    t.request(longEdge: nil, fps: 60, autoFPS: true, remote: true)
    run(&t, .healthy, 20)
    run(&t, .pressured, 3)
    eq(t.caps.fps, 24, "the rate fell")
    t.request(longEdge: nil, fps: 60, autoFPS: false, remote: true)
    t.request(longEdge: nil, fps: 60, autoFPS: true, remote: true)
    eq(t.caps.fps, 30, "re-enabling Auto starts the rate over at 30")
}

// MARK: only a fully manual request drops the settle debt

do {
    var s = Policy.State()
    s.request(longEdge: nil, fps: 60, autoFPS: true, remote: true)
    run(&s, .healthy, 20)
    run(&s, .pressured, 3)
    s.request(longEdge: nil, fps: 60, autoFPS: false, remote: true) // rate manual, edge still Auto
    run(&s, .healthy, 20)
    eq(s.caps.longEdge, 1280, "a one-dimension toggle keeps the other dimension's settle window")
    run(&s, .healthy, 20)
    eq(s.caps.longEdge, 1920, "the continuing Auto edge raises after its own twenty healthy seconds")
}

// MARK: one viewer's toggle leaves the other viewer's streak alone

do {
    var a = Policy.State(), b = Policy.State()
    a.request(longEdge: nil, fps: 60, autoFPS: true, remote: true)
    b.request(longEdge: nil, fps: 60, autoFPS: true, remote: true)
    run(&a, .healthy, 19)
    run(&b, .healthy, 19)
    a.request(longEdge: nil, fps: 60, autoFPS: false, remote: true)
    run(&a, .healthy, 1)
    run(&b, .healthy, 1)
    eq(b.caps.longEdge, 1920, "viewer B raised on its twentieth healthy second")
    eq(a.caps.longEdge, 1280, "viewer A's toggle reset only A")
    run(&a, .healthy, 19)
    eq(a.caps.longEdge, 1920, "viewer A raised after twenty fresh healthy seconds")
    eq(b.caps, Caps(longEdge: 1920, fps: 60, autoLongEdge: true, autoFPS: true),
       "viewer B did not move again")
}

if failures > 0 {
    print("\(failures) failed")
    exit(1)
}
print("cross-viewer timeline: all ok")
