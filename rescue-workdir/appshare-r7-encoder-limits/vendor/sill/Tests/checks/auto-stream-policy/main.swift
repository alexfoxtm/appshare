// AutoStreamPolicy (Sources/SillHost/AutoStreamPolicy.swift), compiled as it is:
//
//   Tests/checks/auto-stream-policy/run.sh
//
// What it checks: a remote Mirror's Auto stream opens small and cheap instead of at the display's
// own size, grows only after sustained good delivery, falls promptly under persistent pressure,
// and never oscillates; explicit long edges and rates are the viewer's and stay put; a legacy
// viewer keeps the rate it asked for; and nothing moves at home.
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

func good(_ state: inout Policy.State, _ seconds: Int) {
    for _ in 0..<seconds { state.sample(congested: false) }
}
func bad(_ state: inout Policy.State, _ seconds: Int) {
    for _ in 0..<seconds { state.sample(congested: true) }
}

// MARK: Auto's first step: remote opens at 1280 and 30, not the display's size and full rate

do {
    var s = Policy.State()
    s.request(longEdge: nil, fps: 60, autoFPS: true, remote: true)
    eq(s.caps, Caps(longEdge: 1280, fps: 30, autoLongEdge: true, autoFPS: true),
       "a remote Auto Mirror starts at 1280 and 30")
    check(s.auto, "both dimensions are Auto")
}

// MARK: the rate ladder: 30, 60 after 8 good seconds, 24 after 3 bad ones

do {
    var s = Policy.State()
    s.request(longEdge: nil, fps: 60, autoFPS: true, remote: true)
    good(&s, 7)
    eq(s.caps.fps, 30, "7 good seconds keep 30")
    check(s.sample(congested: false), "the 8th good second changes the caps")
    eq(s.caps.fps, 60, "8 good seconds raise the rate to 60")
    bad(&s, 2)
    eq(s.caps.fps, 60, "2 congested seconds keep 60 (pressure must persist)")
    check(s.sample(congested: true), "the 3rd congested second changes the caps")
    eq(s.caps.fps, 24, "3 congested seconds fall to 24")
}

// MARK: the long edge: 1280 until 20 good seconds, then 1920

do {
    var s = Policy.State()
    s.request(longEdge: nil, fps: 60, autoFPS: true, remote: true)
    good(&s, 19)
    eq(s.caps.longEdge, 1280, "19 good seconds keep the 1280 edge")
    good(&s, 1)
    eq(s.caps.longEdge, 1920, "20 good seconds raise the edge to 1920")
}

// MARK: one persistent pressure fall takes both Auto dimensions down

do {
    var s = Policy.State()
    s.request(longEdge: nil, fps: 60, autoFPS: true, remote: true)
    good(&s, 20)
    eq(s.caps, Caps(longEdge: 1920, fps: 60, autoLongEdge: true, autoFPS: true), "healthy: 1920 at 60")
    bad(&s, 3)
    eq(s.caps, Caps(longEdge: 1280, fps: 24, autoLongEdge: true, autoFPS: true),
       "3 congested seconds fall to 1280 at 24")
    check(!s.sample(congested: true), "a further congested second at the floor changes nothing")
}

// MARK: no oscillation: an alternating link never raises after a fall

do {
    var s = Policy.State()
    s.request(longEdge: nil, fps: 60, autoFPS: true, remote: true)
    good(&s, 20)
    bad(&s, 3)
    let fallen = s.caps
    for _ in 0..<20 {
        good(&s, 10)
        bad(&s, 3)
    }
    eq(s.caps, fallen, "20 rounds of 10 good and 3 bad seconds never raise after a fall")
    // And it is not stuck: after a clean run it recovers, the rate first, then the edge.
    good(&s, 20)
    eq(s.caps.fps, 24, "the settle window counts before any raise")
    good(&s, 8)
    eq(s.caps.fps, 30, "then the rate takes its first step back")
    good(&s, 8)
    eq(s.caps.fps, 60, "and its second")
    good(&s, 4)
    eq(s.caps.longEdge, 1920, "the edge follows after its own 20 good seconds")
}

// MARK: explicit choices are the viewer's, not pressure's

do {
    var s = Policy.State()
    s.request(longEdge: 2560, fps: 120, autoFPS: false, remote: true)
    eq(s.caps, Caps(longEdge: 2560, fps: 120, autoLongEdge: false, autoFPS: false),
       "an explicit edge and rate are taken as asked")
    bad(&s, 30)
    good(&s, 30)
    eq(s.caps, Caps(longEdge: 2560, fps: 120, autoLongEdge: false, autoFPS: false),
       "nothing moves when both are explicit")
    check(!s.auto, "neither dimension is Auto")
}

// MARK: the dimensions are independent

do {
    var s = Policy.State()
    // An explicit rate with an Auto edge: pressure moves only the edge.
    s.request(longEdge: nil, fps: 30, autoFPS: false, remote: true)
    eq(s.caps, Caps(longEdge: 1280, fps: 30, autoLongEdge: true, autoFPS: false),
       "an Auto edge with an explicit rate starts at 1280")
    good(&s, 20)
    eq(s.caps, Caps(longEdge: 1920, fps: 30, autoLongEdge: true, autoFPS: false),
       "the edge grows and the explicit 30 stays")
    bad(&s, 3)
    eq(s.caps, Caps(longEdge: 1280, fps: 30, autoLongEdge: true, autoFPS: false),
       "the edge falls and the explicit 30 stays")

    // An explicit edge with an Auto rate: pressure moves only the rate.
    s = Policy.State()
    s.request(longEdge: 3840, fps: 60, autoFPS: true, remote: true)
    eq(s.caps, Caps(longEdge: 3840, fps: 30, autoLongEdge: false, autoFPS: true),
       "an explicit edge with an Auto rate starts at 30")
    good(&s, 8)
    eq(s.caps, Caps(longEdge: 3840, fps: 60, autoLongEdge: false, autoFPS: true),
       "the rate grows and the explicit 3840 stays")
    bad(&s, 3)
    eq(s.caps, Caps(longEdge: 3840, fps: 24, autoLongEdge: false, autoFPS: true),
       "the rate falls and the explicit 3840 stays")
}

// MARK: legacy viewers keep the rate they asked for; an absent edge is still Auto

do {
    var s = Policy.State()
    s.request(longEdge: nil, fps: 60, autoFPS: nil, remote: true)
    eq(s.caps, Caps(longEdge: 1280, fps: 60, autoLongEdge: true, autoFPS: false),
       "autoFPS nil keeps the requested 60, while an absent edge is Auto")
    bad(&s, 30)
    eq(s.caps.fps, 60, "the legacy rate never moves under pressure")
    eq(s.caps.longEdge, 1280, "the Auto edge stays at its floor")
}

// MARK: Auto never asks for more than the viewer's own rate

do {
    var s = Policy.State()
    s.request(longEdge: nil, fps: 30, autoFPS: true, remote: true)
    eq(s.caps.fps, 30, "a 30 fps viewer starts at 30")
    good(&s, 40)
    eq(s.caps.fps, 30, "healthy delivery never passes the viewer's 30")
    eq(s.caps.longEdge, 1920, "its edge still grows")
    s.request(longEdge: nil, fps: 60, autoFPS: true, remote: true)
    good(&s, 8)
    eq(s.caps.fps, 60, "a later 60 request lets the rate grow")
    s.request(longEdge: nil, fps: 30, autoFPS: true, remote: true)
    eq(s.caps.fps, 30, "a later 30 request clamps the level it reached")
}

// MARK: a request keeps the level and restarts the dwell

do {
    var s = Policy.State()
    s.request(longEdge: nil, fps: 60, autoFPS: true, remote: true)
    good(&s, 7)
    s.request(longEdge: nil, fps: 60, autoFPS: true, remote: true)
    eq(s.caps.fps, 30, "a repeated request keeps the level Auto reached")
    good(&s, 7)
    eq(s.caps.fps, 30, "the dwell restarted: 7 good seconds after a request raise nothing")
    good(&s, 1)
    eq(s.caps.fps, 60, "the 8th does")

    good(&s, 12)
    let reached = s.caps
    eq(reached.longEdge, 1920, "20 good seconds raised the edge")
    s.request(longEdge: nil, fps: 60, autoFPS: true, remote: true)
    eq(s.caps, reached, "and a repeated request keeps that too")
}

// MARK: home is untouched

do {
    var s = Policy.State()
    s.request(longEdge: nil, fps: 60, autoFPS: true, remote: false)
    eq(s.caps, Caps(longEdge: nil, fps: 60, autoLongEdge: true, autoFPS: true),
       "at home an Auto edge is no cap and an Auto rate is the requested one")
    bad(&s, 30)
    good(&s, 30)
    eq(s.caps, Caps(longEdge: nil, fps: 60, autoLongEdge: true, autoFPS: true),
       "at home no sample changes anything")
    check(!s.sample(congested: true), "a home sample reports no change")
}

// MARK: a fall renews the settle window even at the floor

do {
    var s = Policy.State()
    s.request(longEdge: nil, fps: 60, autoFPS: true, remote: true)
    good(&s, 20)
    bad(&s, 3)
    eq(s.caps.fps, 24, "fallen to 24")
    good(&s, 19)
    eq(s.caps.fps, 24, "19 good seconds after a fall raise nothing")
    bad(&s, 1)
    good(&s, 19)
    eq(s.caps.fps, 24, "one bad second renews the window")
    good(&s, 1)
    eq(s.caps.fps, 24, "and the 20th good second is still the window")
    good(&s, 7)
    eq(s.caps.fps, 24, "7 good seconds after that raise nothing")
    good(&s, 1)
    eq(s.caps.fps, 30, "the first step comes on the 8th")
}

// MARK: the server's transition-only pressure reports still drive the policy

do {
    // StreamServer's MirrorPressure reports only transitions: true after two pressured seconds,
    // false after two healthy ones, then nothing while the reading holds. The coordinator holds
    // the level and samples it once a second, which is what this drives.
    var level: Bool?
    var transitions: [(second: Int, congested: Bool)] = [(2, true), (7, false)]
    func second(_ s: inout Policy.State, _ number: Int) {
        while let first = transitions.first, first.second == number {
            level = first.congested
            transitions.removeFirst()
        }
        if let level { s.sample(congested: level) }
    }

    var s = Policy.State()
    s.request(longEdge: nil, fps: 60, autoFPS: true, remote: true)
    for number in 1...6 { second(&s, number) }
    eq(s.caps, Caps(longEdge: 1280, fps: 24, autoLongEdge: true, autoFPS: true),
       "one pressure transition (held for 5 seconds) still falls")
    for number in 7...50 { second(&s, number) }
    eq(s.caps, Caps(longEdge: 1920, fps: 60, autoLongEdge: true, autoFPS: true),
       "one healthy transition (held for 44 seconds) still promotes")

    // A short healthy window after a fall promotes nothing: the next pressure report comes first.
    var t = Policy.State()
    t.request(longEdge: nil, fps: 60, autoFPS: true, remote: true)
    level = nil
    transitions = [(2, true), (7, false), (12, true)]
    for number in 1...11 { second(&t, number) }
    eq(t.caps, Caps(longEdge: 1280, fps: 24, autoLongEdge: true, autoFPS: true),
       "5 healthy seconds between pressure reports promote nothing")
}

if failures > 0 {
    print("\(failures) failed")
    exit(1)
}
print("all ok")
