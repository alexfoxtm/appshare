// Mirror encoder limits: what one viewer's Mirror actually asks the HEVC encoder for, from the
// real AutoStreamPolicy and StreamRate and HEVCEncoder's own sizing (run.sh takes `output` from
// HEVCEncoder.swift, since it is private and its file links VideoToolbox).
//
//   Tests/checks/mirror-encoder-limits/run.sh
//
// What it checks: on a 5K display, a remote Auto Mirror opens at 1280×720 and 30, grows to
// 1920×1080 at 60 after sustained good delivery, and falls back to 1280×720 at 24 when pressure
// persists; a manual long edge or rate is the viewer's and pressure never moves it; the hardware
// budget still caps what the encoder makes of any ask (3840×2160 is 60, the full display 30);
// odd sides round down to even; and the bitrate target follows the smaller picture.
import Foundation

var checks = 0, failures = 0
func check(_ ok: Bool, _ what: String) {
    checks += 1
    if ok { print("ok   \(what)") } else { failures += 1; print("FAIL \(what)") }
}
func eq<T: Equatable>(_ got: T, _ want: T, _ what: String) {
    check(got == want, "\(what): \(got)" + (got == want ? "" : " (want \(want))"))
}
func near(_ got: Double, _ want: Double, _ what: String) {
    check(abs(got - want) < 1e-9, "\(what): \(got)" + (abs(got - want) < 1e-9 ? "" : " (want \(want))"))
}

typealias Policy = AutoStreamPolicy

/// The picture one viewer's Mirror actually asks for: the size and rate HEVCEncoder.output makes
/// of the source at the policy's caps. A 5K display is the source unless a case says otherwise.
struct Picture: Equatable, CustomStringConvertible {
    let width: Int, height: Int, fps: Int
    var description: String { "\(width)×\(height) at \(fps)" }
}
let display = (width: 5120, height: 2880)
let laptop = (width: 3024, height: 1964)

func encoder(_ caps: Policy.Caps, _ source: (width: Int, height: Int) = display,
             baseFPS: Int = 60) -> Picture {
    let o = hevcOutput(width: source.width, height: source.height, baseFPS: baseFPS, software: false,
                       maxLongEdge: caps.longEdge, fps: caps.fps)
    return Picture(width: o.width, height: o.height, fps: o.fps)
}

func good(_ s: inout Policy.State, _ seconds: Int) { for _ in 0..<seconds { s.sample(congested: false) } }
func bad(_ s: inout Policy.State, _ seconds: Int) { for _ in 0..<seconds { s.sample(congested: true) } }

// MARK: Auto opens small and cheap: 1280×720 at 30, not the display at its full rate

do {
    var s = Policy.State()
    s.request(longEdge: nil, fps: 60, autoFPS: true, remote: true)
    eq(s.caps, Policy.Caps(longEdge: 1280, fps: 30, autoLongEdge: true, autoFPS: true),
       "a remote Auto Mirror opens at a 1280 edge and 30 fps")
    eq(encoder(s.caps), Picture(width: 1280, height: 720, fps: 30),
       "so the encoder runs 1280×720 at 30, not the 5K display")
}

do {
    var s = Policy.State()
    s.request(longEdge: nil, fps: 120, autoFPS: true, remote: true)   // a ProMotion viewer
    eq(encoder(s.caps), Picture(width: 1280, height: 720, fps: 30),
       "a viewer that can take 120 still opens at 30")
}

// MARK: sustained good delivery: 60 at 1280, then 1920 at 60

do {
    var s = Policy.State()
    s.request(longEdge: nil, fps: 120, autoFPS: true, remote: true)
    good(&s, 8)
    eq(encoder(s.caps), Picture(width: 1280, height: 720, fps: 60),
       "8 good seconds raise the rate to 60 at the same 1280 edge")
    good(&s, 12)
    eq(encoder(s.caps), Picture(width: 1920, height: 1080, fps: 60),
       "20 good seconds raise the edge: 1920×1080 at 60")
}

// MARK: persistent pressure: 1280×720 at 24, and there it stays

do {
    var s = Policy.State()
    s.request(longEdge: nil, fps: 120, autoFPS: true, remote: true)
    good(&s, 20)
    eq(encoder(s.caps), Picture(width: 1920, height: 1080, fps: 60), "healthy: 1920×1080 at 60")
    bad(&s, 3)
    eq(encoder(s.caps), Picture(width: 1280, height: 720, fps: 24),
       "3 congested seconds fall to 1280×720 at 24")
    bad(&s, 10)
    eq(encoder(s.caps), Picture(width: 1280, height: 720, fps: 24), "and a further 10 keep it at the floor")
}

// MARK: manual choices are the viewer's; the hardware budget is still the encoder's

do {
    var s = Policy.State()
    s.request(longEdge: 3840, fps: 120, autoFPS: false, remote: true)
    eq(s.caps, Policy.Caps(longEdge: 3840, fps: 120, autoLongEdge: false, autoFPS: false),
       "a 3840 edge and 120 fps are taken as asked")
    eq(encoder(s.caps), Picture(width: 3840, height: 2160, fps: 60),
       "but the encoder makes 3840×2160 at 60: 8.3 MP fits about 62 fps")

    s.request(longEdge: 3840, fps: 60, autoFPS: false, remote: true)
    eq(encoder(s.caps), Picture(width: 3840, height: 2160, fps: 60), "a 3840 edge at 60 keeps 60")
    s.request(longEdge: 3840, fps: 90, autoFPS: false, remote: true)
    eq(encoder(s.caps), Picture(width: 3840, height: 2160, fps: 60), "90 also makes 60")
    s.request(longEdge: 3840, fps: 48, autoFPS: false, remote: true)
    eq(encoder(s.caps), Picture(width: 3840, height: 2160, fps: 48), "48 fits and is kept")
    s.request(longEdge: 2560, fps: 120, autoFPS: false, remote: true)
    eq(encoder(s.caps), Picture(width: 2560, height: 1440, fps: 120), "2560×1440 fits 120")
    s.request(longEdge: 2560, fps: 90, autoFPS: false, remote: true)
    eq(encoder(s.caps), Picture(width: 2560, height: 1440, fps: 90), "90 fits at 2560×1440 and is kept")
    s.request(longEdge: 1920, fps: 120, autoFPS: false, remote: true)
    eq(encoder(s.caps), Picture(width: 1920, height: 1080, fps: 120), "1920×1080 fits 120")
    s.request(longEdge: 1280, fps: 120, autoFPS: false, remote: true)
    eq(encoder(s.caps), Picture(width: 1280, height: 720, fps: 120), "1280×720 fits 120")
}

// MARK: an Auto edge with an explicit rate, and the reverse

do {
    var s = Policy.State()
    s.request(longEdge: nil, fps: 120, autoFPS: false, remote: true)
    eq(encoder(s.caps), Picture(width: 1280, height: 720, fps: 120),
       "an Auto edge with an explicit 120 runs 1280×720 at 120")
    good(&s, 20)
    eq(encoder(s.caps), Picture(width: 1920, height: 1080, fps: 120),
       "the edge grows to 1920×1080 and the explicit 120 stays")

    s = Policy.State()
    s.request(longEdge: 3840, fps: 120, autoFPS: true, remote: true)
    eq(encoder(s.caps), Picture(width: 3840, height: 2160, fps: 30),
       "a fixed 3840 edge with Auto rate opens at 30")
    good(&s, 8)
    eq(encoder(s.caps), Picture(width: 3840, height: 2160, fps: 60),
       "and grows to 60, which 8.3 MP still fits")
    bad(&s, 3)
    eq(encoder(s.caps), Picture(width: 3840, height: 2160, fps: 24),
       "pressure falls the rate to 24")
    eq(s.caps.longEdge, 3840, "and leaves the manual edge alone")
}

// MARK: a legacy viewer keeps its rate, and the encoder still holds it

do {
    var s = Policy.State()
    s.request(longEdge: 3840, fps: 120, autoFPS: nil, remote: true)
    eq(s.caps.fps, 120, "a legacy viewer (autoFPS nil) keeps the 120 it asked for")
    eq(encoder(s.caps), Picture(width: 3840, height: 2160, fps: 60), "the encoder still holds it to 60")
}

// MARK: the source's shape: a long edge past it changes nothing, odd sides go even

do {
    var s = Policy.State()
    s.request(longEdge: 3840, fps: 120, autoFPS: false, remote: true)
    eq(encoder(s.caps, (1280, 720)), Picture(width: 1280, height: 720, fps: 120),
       "an edge past a small source's own size changes nothing")
    s.request(longEdge: 1280, fps: 120, autoFPS: false, remote: true)
    eq(encoder(s.caps, laptop), Picture(width: 1280, height: 830, fps: 120),
       "a 3024×1964 source at a 1280 edge: 1280×830, sides even")
    eq(encoder(s.caps, (1440, 2560)), Picture(width: 720, height: 1280, fps: 120),
       "upright: 720×1280")
}

// MARK: no long edge (the display's own size): the hardware budget is the limit

do {
    var s = Policy.State()
    s.request(longEdge: nil, fps: 60, autoFPS: true, remote: false)
    eq(encoder(s.caps), Picture(width: 5120, height: 2880, fps: 30),
       "the full display at 60 only makes 30 (14.7 MP fits about 35)")
    s.request(longEdge: nil, fps: 120, autoFPS: true, remote: false)
    eq(encoder(s.caps), Picture(width: 5120, height: 2880, fps: 30), "at 120 also 30")
    s.request(longEdge: nil, fps: 48, autoFPS: true, remote: false)
    eq(encoder(s.caps), Picture(width: 5120, height: 2880, fps: 30), "48 steps down to 30")
    s.request(longEdge: nil, fps: 24, autoFPS: true, remote: false)
    eq(encoder(s.caps), Picture(width: 5120, height: 2880, fps: 24), "24 is kept as asked, under the ladder's 30")
}

// MARK: the bitrate target follows the picture

do {
    var s = Policy.State()
    s.request(longEdge: nil, fps: 120, autoFPS: true, remote: true)
    near(hevcOutput(width: display.width, height: display.height, baseFPS: 60, software: false,
                    maxLongEdge: s.caps.longEdge, fps: s.caps.fps).bitrateScale, 0.03125,
         "1280×720 at 30 scales the bitrate to 1/32 of the 5K picture at 60")
    good(&s, 20)
    near(hevcOutput(width: display.width, height: display.height, baseFPS: 60, software: false,
                    maxLongEdge: s.caps.longEdge, fps: s.caps.fps).bitrateScale, 0.140625,
         "1920×1080 at 60 scales it to 9/64")
    bad(&s, 3)
    near(hevcOutput(width: display.width, height: display.height, baseFPS: 60, software: false,
                    maxLongEdge: s.caps.longEdge, fps: s.caps.fps).bitrateScale, 0.025,
         "1280×720 at 24 scales it to 1/40")
}

if failures > 0 {
    print("\(failures) failed of \(checks)")
    exit(1)
}
print("all \(checks) ok")
