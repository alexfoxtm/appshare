// H10 (docs/remote-bundle-plan.md §6 and §11): Sources/SillHost/LinkJudge.swift on its own, compiled
// with StreamProtocol's HostSettings.swift (QualityPreset) as one module by build.sh:
//
//   Tests/checks/link-judge/build.sh . .build/checks/link-judge/check && .build/checks/link-judge/check
//
// What it checks: a short second; behind at exactly 3 short seconds of the last 5, fine again after 5
// clean ones in a row, still seconds as clean; stalled after 3 seconds with bytes waiting, none taken
// and nothing heard, and not when the device was heard (a keyframe crossing a slow link); the stall's
// end, to behind or to fine; a restart's reset, and which restarts judge afresh (another quality, or
// no stream: never one that keeps it); the carried rate (3 measured seconds, their mean); the
// report once more when the rate is first measured, once a spell; the suggestion at 60 and 120 fps,
// Low when none fits, one step down without a measure, Standard only with Low from Retina, the same
// bitrate at Standard below Low, nothing at Low · Standard, never higher; the host's lines. Then a
// model of the rules against 20,000 random runs; the away ladder's long-path upward trial on a simulated
// 560 ms link (LongPath, below). (The rule that frames before a device's first
// keyframe do not count is StreamServer's, not the judge's: the pacing harness's slowkfB case, H11,
// fails without it.)
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
var failures = 0
func check(_ ok: Bool, _ what: String) {
    print("\(ok ? "ok" : "FAIL") \(what)")
    if !ok { failures += 1 }
}
func eq<T: Equatable>(_ a: T, _ b: T, _ what: String) { check(a == b, "\(what): \(a)" + (a == b ? "" : " (want \(b))")) }

typealias S = LinkJudge.Second
/// A short second (6 of 60 withheld), a clean one (60 sent), a still one (nothing), and one of a dead
/// path (nothing taken, bytes waiting, nothing heard).
let short = S(sent: 54, withheld: 6, taken: 100_000, waiting: 50_000, heard: true)
let clean = S(sent: 60, withheld: 0, taken: 300_000, waiting: 4_000, heard: true)
let still = S(sent: 0, withheld: 0, taken: 200, waiting: 0, heard: true)
let dead = S(sent: 0, withheld: 40, taken: 0, waiting: 900_000, heard: false)

/// The states after each second, and the verdicts' states (with `r` for a reset), as strings.
func run(_ seconds: [S], judge: LinkJudge = LinkJudge()) -> (states: String, verdicts: [LinkJudge.Verdict], judge: LinkJudge) {
    var j = judge
    var states: [String] = []
    var verdicts: [LinkJudge.Verdict] = []
    for s in seconds {
        if let v = j.close(s) { verdicts.append(v) }
        states.append(["fine": "F", "behind": "B", "stalled": "S"]["\(j.state)"]!)
    }
    return (states.joined(), verdicts, j)
}

// MARK: A short second

check(!LinkJudge.isShort(S(sent: 58, withheld: 2, taken: 0, waiting: 0, heard: true)), "2 of 60 withheld is not short")
check(!LinkJudge.isShort(S(sent: 57, withheld: 3, taken: 0, waiting: 0, heard: true)), "3 of 60 is not short (5 %)")
check(LinkJudge.isShort(S(sent: 54, withheld: 6, taken: 0, waiting: 0, heard: true)), "6 of 60 is short (10 %)")
check(LinkJudge.isShort(S(sent: 17, withheld: 3, taken: 0, waiting: 0, heard: true)), "3 of 20 is short")
check(!LinkJudge.isShort(S(sent: 0, withheld: 0, taken: 0, waiting: 0, heard: true)), "a still second is not short")
check(LinkJudge.isShort(S(sent: 0, withheld: 3, taken: 0, waiting: 0, heard: true)), "3 withheld and none sent is short")

// MARK: Behind and fine again

eq(run([short, short]).states, "FF", "2 short seconds stay fine")
eq(run([short, short, short]).states, "FFB", "behind at the third short second")
eq(run([short, clean, short, clean, short]).states, "FFFFB", "behind at 3 short of 5")
eq(run([short, clean, clean, clean, short, short]).states, "FFFFFF", "3 short in 6 but only 2 in the last 5: fine")
let behind3 = [short, short, short]
eq(run(behind3 + [clean, clean, clean, clean]).states, "FFBBBBB", "4 clean seconds in a row stay behind")
eq(run(behind3 + [clean, clean, clean, clean, clean]).states, "FFBBBBBF", "fine after 5 clean seconds in a row")
eq(run(behind3 + [clean, clean, still, still, clean]).states, "FFBBBBBF", "still seconds count as clean")
eq(run(behind3 + [clean, clean, clean, clean, short, clean, clean, clean, clean, clean]).states, "FFBBBBBBBBBBF",
   "a short second restarts the clean count")
do {
    let r = run(behind3 + [clean, clean, clean, clean, clean])
    eq(r.verdicts.map { "\($0.state)" }, ["behind", "fine"], "one report at behind and one at fine")
    check(r.verdicts.allSatisfy { !$0.reset }, "…neither a reset")
    eq(r.verdicts.first?.withheld, 6, "the report carries the second's withheld frames")
    eq(r.verdicts.first?.offered, 60, "…of the second's offered frames")
}

// MARK: Stalled

eq(run([dead, dead]).states, "FF", "2 dead seconds stay fine")
eq(run([dead, dead, dead]).states, "FFS", "stalled at the third dead second")
do {
    var heard = dead; heard.heard = true
    eq(run([heard, heard, heard]).states, "FFB", "3 seconds of nothing taken while the device was heard: not stalled (behind, frames withheld)")
    var slowKeyframe = still; slowKeyframe.taken = 0; slowKeyframe.waiting = 1_600_000
    eq(run([slowKeyframe, slowKeyframe, slowKeyframe, slowKeyframe]).states, "FFFF",
       "a keyframe crossing a slow link (nothing taken, bytes waiting, the device pinging): fine")
    var empty = dead; empty.waiting = 0
    eq(run([empty, empty, empty]).states, "FFB", "nothing taken and nothing waiting is no stall")
    var takenAlone = dead; takenAlone.taken = 5_000
    eq(run([dead, dead, takenAlone, dead, dead]).states, "FFBBB", "a second with bytes taken breaks the stall count")
}
eq(run([dead, dead, dead, dead]).states, "FFSS", "stalled while it lasts")
do {
    var back = clean; back.heard = true
    eq(run([dead, dead, dead, back]).states, "FFSB", "a stall ends at the first second anything is taken or heard: behind (3 of 5 short)")
    let r = run([clean, clean, clean, still, still]).judge
    var quiet = dead; quiet.withheld = 0
    eq(run([quiet, quiet, quiet, clean], judge: r).states, "FFSF", "…fine when fewer than 3 of the last 5 were short")
    var heardOnly = dead; heardOnly.heard = true; heardOnly.withheld = 0
    eq(run([quiet, quiet, quiet, heardOnly], judge: r).states, "FFSF", "…and ends as soon as the device is heard, nothing taken")
}
do {
    let r = run(behind3 + [dead, dead, dead, clean, clean, clean, clean, clean, clean])
    // The second that ends the stall is the first of the 5 clean ones.
    eq(r.states, "FFBBBSBBBBFF", "behind → stalled → behind → fine")
    // Between the changes, reports that only carry the rate as it falls (a quarter or more each).
    let changes = r.verdicts.map { "\($0.state)" }.reduce(into: [String]()) { if $0.last != $1 { $0.append($1) } }
    eq(changes, ["behind", "stalled", "behind", "fine"], "…a report at each change")
    eq(r.verdicts[1].waiting, 900_000, "the stalled report carries what waits")
}

// MARK: A restart

do {
    var r = run(behind3).judge
    let v = r.reset()
    check(v?.state == .fine && v?.reset == true, "a reset from behind reports fine, marked as a reset")
    eq(r.state, .fine, "…and the state is fine")
    eq(run([short, short], judge: r).states, "FF", "…and the window is cleared: 2 short seconds after it stay fine")
    var f = LinkJudge()
    check(f.reset() == nil, "a reset from fine reports nothing")
    var s = run([dead, dead, dead]).judge
    check(s.reset()?.reset == true, "a reset from stalled reports fine, marked as a reset")
}
do {
    // Which restarts judge afresh (the review of 2026-09-27): another quality, or no stream; never a
    // restart that keeps it (a window picked, a rotation), which clearing made the device's line go
    // and come back, spoken again.
    typealias Q = LinkJudge.Quality
    let pro = Q(bitrate: 40_000_000, fps: 60, captureScale: 2)
    check(!LinkJudge.judgedAfresh(from: pro, to: pro), "a restart at the same quality keeps the judgement")
    check(LinkJudge.judgedAfresh(from: pro, to: Q(bitrate: 4_000_000, fps: 60, captureScale: 2)), "another bitrate: afresh")
    check(LinkJudge.judgedAfresh(from: pro, to: Q(bitrate: 40_000_000, fps: 120, captureScale: 2)), "another rate: afresh")
    check(LinkJudge.judgedAfresh(from: pro, to: Q(bitrate: 40_000_000, fps: 60, captureScale: 1)),
          "another resolution alone: afresh (the suggestion Low · Standard from Low · Retina is that)")
    check(LinkJudge.judgedAfresh(from: Q(bitrate: 8_000_000, fps: 60, captureScale: 1), to: Q(bitrate: 4_000_000, fps: 120, captureScale: 1)),
          "the same bits a second at another bitrate and rate: afresh (the report names the bitrate per 60 fps)")
    check(LinkJudge.judgedAfresh(from: pro, to: nil), "the stream stops: afresh")
    check(LinkJudge.judgedAfresh(from: nil, to: pro), "a stream starts: afresh")
    check(!LinkJudge.judgedAfresh(from: nil, to: nil), "nothing streamed and nothing streams: nothing to do")
}

// MARK: The carried rate

do {
    func m(_ taken: Int) -> S { S(sent: 30, withheld: 30, taken: taken, waiting: 200_000, heard: true) }
    var j = LinkJudge()
    _ = j.close(m(0)); _ = j.close(m(0))
    check(j.carriedKbps == nil, "the carried rate needs 3 measured seconds")
    _ = j.close(m(2_250_000))
    eq(j.carriedKbps, 6_000, "0, 0 and 2.25 MB read 6 Mbps (a mean; a median would read 0)")
    var k = LinkJudge()
    for taken in [1_000_000, 1_000_000] { _ = k.close(m(taken)) }
    _ = k.close(S(sent: 60, withheld: 0, taken: 5_000_000, waiting: 16 * 1024 - 1, heard: true))
    check(k.carriedKbps == nil, "a second that ended with under 16 KB waiting is not measured")
    _ = k.close(S(sent: 60, withheld: 0, taken: 400_000, waiting: 16 * 1024, heard: true))
    eq(k.carriedKbps, 6_400, "one that ended with 16 KB is: (1 + 1 + 0.4 MB) / 3 = 6.4 Mbps")
    var w = LinkJudge()
    for taken in [1_000_000, 1_000_000, 1_000_000, 1_000_000, 1_000_000, 4_000_000] { _ = w.close(m(taken)) }
    eq(w.carriedKbps, 12_800, "only the last 5 seconds count: (4 × 1 + 4 MB) / 5 = 12.8 Mbps")
}
do {
    func m(_ withheld: Int) -> S { S(sent: 60 - withheld, withheld: withheld, taken: 750_000, waiting: 300_000, heard: true) }
    let r = run([m(20), m(20), m(20), m(20), m(20), m(20)])
    eq(r.verdicts.count, 1, "behind with its rate measured at once: one report, not another for the rate")
    check(r.verdicts.first?.carriedKbps == 6_000, "…carrying the rate: 6 Mbps")
    var unmeasured = m(20); unmeasured.waiting = 1_000
    let late = run([unmeasured, unmeasured, unmeasured, m(20), m(20), m(20), m(20)])
    eq(late.verdicts.map { $0.carriedKbps == nil ? "nil" : "rate" }, ["nil", "rate"], "behind without a rate, then one report when it is measured")
    let twice = run([unmeasured, unmeasured, unmeasured, m(20), m(20), m(20), m(20), m(20), m(20)])
    eq(twice.verdicts.count, 2, "…and none after that within the spell")
    // The first seconds read high while the buffers fill: a rate that moves by a quarter or more is
    // reported again, one that moves less is not.
    func t(_ taken: Int) -> S { S(sent: 40, withheld: 20, taken: taken, waiting: 300_000, heard: true) }
    let settling = run([t(1_500_000), t(1_500_000), t(1_500_000), t(1_000_000), t(1_000_000), t(1_000_000), t(1_000_000), t(1_000_000), t(1_000_000)])
    eq(settling.verdicts.map { $0.carriedKbps ?? -1 }, [12_000, 8_800],
       "a rate settling from 12 to 8 Mbps: 12, then 8.8 once it had moved 27 % (8 is 9 % from that: not again)")
    let steady = run([t(1_000_000), t(1_000_000), t(1_000_000), t(1_100_000), t(900_000), t(1_000_000), t(1_150_000)])
    eq(steady.verdicts.count, 1, "a rate that wanders by less than a quarter is not reported again")
    let again = run([unmeasured, unmeasured, unmeasured, m(20), m(20), m(20)] + Array(repeating: clean, count: 5)
                    + [unmeasured, unmeasured, unmeasured, m(20), m(20), m(20)])
    eq(again.verdicts.map { "\($0.state)\($0.carriedKbps == nil ? "" : "+")" }, ["behind", "behind+", "fine", "behind", "behind+"],
       "a new spell reports its rate again once it is measured")
}

// MARK: The suggestion

func sug(_ carried: Int?, _ bitrate: Int, fps: Int = 60, scale: Double = 2) -> String {
    guard let s = LinkJudge.suggestion(carriedKbps: carried, bitrate: bitrate, fps: fps, captureScale: scale) else { return "nil" }
    return "\(s.bitrate / 1_000_000)/\(s.captureScale.map { "\(Int($0))" } ?? "-")"
}
eq(sug(30_000, 40_000_000), "15/-", "Pro on a link that carried 30 Mbps: Balanced (the highest ≤ 21 Mbps at 60 fps)")
eq(sug(30_000, 40_000_000, fps: 120), "8/-", "…at 120 fps: Efficient (16 Mbps ≤ 21; Balanced would be 30)")
eq(sug(35_800, 40_000_000), "25/-", "a link that carried 35.8 Mbps fits High (25 ≤ 25.06)")
eq(sug(35_700, 40_000_000), "15/-", "…35.7 Mbps does not (25 > 24.99)")
eq(sug(3_000, 40_000_000), "4/1", "none fits (3 Mbps carried): Low, with Standard from Retina")
eq(sug(3_000, 40_000_000, scale: 1), "4/-", "…and Low alone at Standard")
eq(sug(nil, 40_000_000), "25/-", "without a measure: one step down (Pro → High)")
eq(sug(nil, 150_000_000), "80/-", "…Extreme → Ultra")
eq(sug(nil, 8_000_000), "4/1", "…Efficient → Low, with Standard from Retina")
eq(sug(nil, 8_000_000, scale: 1), "4/-", "…Low alone from Efficient at Standard")
eq(sug(20_000, 15_000_000), "8/-", "Balanced on 20 Mbps: Efficient, no resolution named")
eq(sug(nil, 4_000_000), "4/1", "Low · Retina: the same bitrate at Standard")
eq(sug(nil, 2_000_000), "2/1", "a hand-set 2 Mbps at Retina: the same bitrate at Standard")
eq(sug(5_000, 4_000_000, scale: 1), "nil", "Low · Standard: nothing lower")
eq(sug(nil, 2_000_000, scale: 1), "nil", "2 Mbps · Standard: nothing lower")
eq(sug(1_000_000, 40_000_000), "25/-", "never above the running bitrate: a gigabit link from Pro is High")
eq(sug(1_000_000, 30_000_000), "25/-", "a hand-set 30 Mbps: High is the highest below it")
eq(sug(nil, 30_000_000, scale: 1), "25/-", "…one step down from it without a measure")

// MARK: The lines

eq(LinkJudge.behindLine(device: "iPad (iPad14,1)", bitrate: 40_000_000, withheld: 52, offered: 58, carriedKbps: 6_400,
                        suggestion: (4_000_000, 1)),
   "Link to iPad (iPad14,1): cannot carry Pro (withheld 52 of 58 frames in the last second; the link carried about 6.4 Mbps); suggesting Low · Standard.",
   "the behind line with a rate and a suggestion that names a resolution")
eq(LinkJudge.behindLine(device: "iPad (iPad14,1)", bitrate: 150_000_000, withheld: 57, offered: 60, carriedKbps: nil,
                        suggestion: (80_000_000, nil)),
   "Link to iPad (iPad14,1): cannot carry Extreme (withheld 57 of 60 frames in the last second); suggesting Ultra.",
   "the behind line without a rate")
eq(LinkJudge.behindLine(device: "iPad (iPad14,1)", bitrate: 4_000_000, withheld: 20, offered: 45, carriedKbps: 2_100, suggestion: nil),
   "Link to iPad (iPad14,1): cannot carry Low (withheld 20 of 45 frames in the last second; the link carried about 2.1 Mbps); nothing lower to suggest.",
   "the behind line with nothing lower")
eq(LinkJudge.stalledLine(device: "iPad (iPad14,1)", waiting: 1_200_000),
   "Link to iPad (iPad14,1): nothing has got through for 3 s, and nothing has come from it (1.2 MB waiting).", "the stalled line")
eq(LinkJudge.fineLine(device: "iPad (iPad14,1)"), "Link to iPad (iPad14,1): keeping up again.", "the fine line")
eq([12_000, 800, 6_449, 6_450].map { LinkJudge.mbps(kbps: $0) }, ["12", "0.8", "6.4", "6.5"], "rates: 12, 0.8, 6.4, 6.5 Mbps")
eq([2_000_000, 1_249_999, 640_000, 999_499].map { LinkJudge.bytes($0) }, ["2 MB", "1.2 MB", "640 kB", "999 kB"], "sizes")

// MARK: A model against random runs

/// The rules as the plan words them, over the whole history, recomputed every second.
struct Model {
    var history: [S] = []
    var state = LinkJudge.State.fine
    mutating func close(_ s: S) -> Bool {
        history.append(s)
        let last5 = history.suffix(5)
        let shorts = last5.filter { $0.withheld >= 3 && 10 * $0.withheld >= $0.sent + $0.withheld }.count
        func deadRun(_ n: Int) -> Bool {
            history.count >= n && history.suffix(n).allSatisfy { $0.taken == 0 && $0.waiting > 0 && !$0.heard }
        }
        func cleanRun(_ n: Int) -> Bool {
            history.count >= n && history.suffix(n).allSatisfy { !($0.withheld >= 3 && 10 * $0.withheld >= $0.sent + $0.withheld) }
        }
        let before = state
        let isDead = s.taken == 0 && s.waiting > 0 && !s.heard
        switch state {
        case .fine: state = deadRun(3) ? .stalled : (shorts >= 3 ? .behind : .fine)
        case .behind: state = deadRun(3) ? .stalled : (cleanRun(5) ? .fine : .behind)
        case .stalled: if !isDead { state = shorts >= 3 ? .behind : .fine }
        }
        return state != before
    }
}
var generator = SystemRandomNumberGenerator()
var mismatches = 0, changes = 0
for _ in 0..<20_000 {
    var j = LinkJudge(), model = Model()
    for _ in 0..<Int.random(in: 1...40, using: &generator) {
        let kind = Int.random(in: 0..<6, using: &generator)
        let withheld = [0, 1, 2, 3, 6, 30][Int.random(in: 0..<6, using: &generator)]
        let s = S(sent: [0, 20, 54, 60][Int.random(in: 0..<4, using: &generator)], withheld: withheld,
                  taken: kind == 0 ? 0 : [0, 1_000, 500_000][Int.random(in: 0..<3, using: &generator)],
                  waiting: [0, 8_000, 300_000][Int.random(in: 0..<3, using: &generator)], heard: Bool.random(using: &generator))
        let v = j.close(s)
        let changed = model.close(s)
        if changed { changes += 1 }
        if j.state != model.state || (changed && v == nil) || (v?.state != nil && v!.state != model.state) { mismatches += 1 }
    }
}
check(mismatches == 0, "20,000 random runs: the judge's state and reports follow the model (\(changes) changes, \(mismatches) mismatches)")

var mobile = CompactQuality.Probe()
mobile.observe(rttMs: 220, now: 1)
mobile.observe(rttMs: 205, now: 2)
eq(mobile.path, .probing, "a single second of elevated RTT cannot select Compact")
mobile.observe(rttMs: 200, now: 3)
eq(mobile.path, .relayed, "sustained elevated RTT selects Compact")
eq(CompactQuality.lowerBitrate(current: 1_200_000, ceiling: 4_000_000, carriedKbps: 300, supported: true),
   250_000, "a negotiated viewer can fit a 300 kbps link")
eq(CompactQuality.lowerBitrate(current: 1_200_000, ceiling: 4_000_000, carriedKbps: 300, supported: false),
   1_200_000, "a legacy viewer keeps the previous floor")

var fast = CompactQuality.Probe()
fast.observe(rttMs: 220, now: 1)
fast.observe(rttMs: 150, now: 2)
fast.observe(rttMs: 149, now: 3)
eq(fast.path, .standard, "a spike followed by normal RTT keeps standard startup")

let ceiling = AwayVideoQuality.Target(bitrate: 15_000_000, fps: 60, scale: 2)
var ladder = AwayVideoQuality(ceiling: ceiling, compact: true)
for _ in 0..<8 { _ = ladder.sample(offered: 15, withheld: 0, carried: 250_000, queuedFor: 0.2, rtt: 0.2) }
check(ladder.target.bitrate == 650_000 && ladder.target.fps == 24, "Compact probes upward after eight clean active seconds")
let firstShort = ladder.sample(offered: 24, withheld: 10, carried: 300_000, queuedFor: 0.8, rtt: 0.2)
let secondShort = ladder.sample(offered: 24, withheld: 10, carried: 300_000, queuedFor: 0.8, rtt: 0.2)
check(firstShort == nil && secondShort?.fps == 15, "two short seconds return the ladder to the deliverable rung")

var collapse = AwayVideoQuality(ceiling: ceiling, compact: false)
let immediate = collapse.sample(offered: 60, withheld: 39, carried: 3_950_000, queuedFor: 1.1, rtt: 0.2,
                                staleDelivery: true)
check(immediate?.bitrate == 2_500_000, "severe live pressure on stale video steps down in one sample")

var queued = AwayVideoQuality(ceiling: ceiling, compact: true)
for _ in 0..<8 { _ = queued.sample(offered: 15, withheld: 0, carried: 250_000, queuedFor: 0.4, rtt: 0.3) }
check(queued.target.bitrate == CompactQuality.bitrate, "high RTT cannot relax the age limit for an upstep")

// The long path's trial (RTT floor 560 ms): a simulated link with its rate, the propagation and jitter of
// bottleneck.py (order kept downstream, ±J/2 each way), and an encoder like the harness's FakeEncoder: a
// keyframe every `gop` seconds (and at each capture change) whose bytes the delta frames' share of the
// target pays for. Every frame is acknowledged when it has crossed and its acknowledgement has come back;
// a keyframe's acknowledgement measures the link, as the server's does. `now` is the monotonic clock; the
// wall clock is `now + wallOffset`.
struct Lcg { var x: UInt64; mutating func unit() -> Double { x = x &* 6364136223846793005 &+ 1442695040888963407; return Double(x >> 11) / Double(1 << 53) } }
struct LongPath {
    var quality = AwayVideoQuality(ceiling: ceiling, compact: true)
    var link: Double                     // bits per second
    var oneWay = 0.28
    var jitter = 0.0                     // ±jitter/2 each way
    var rng = Lcg(x: 1)
    var gop: Double? = 4                 // periodic keyframes
    var offeredShare = 1.0               // what the encoder makes of its delta frames' share (VBR)
    var pulseOffer: Double?              // the delta frames' rate during a pulse, bit/s, whatever its target
    var measureKeyframes = true          // false: no keyframe's delivery is measured
    var now = 0.0
    var wallOffset = 1_000.0
    var sent: UInt64 = 0
    var acknowledged: UInt64 = 0
    var linkFree = 0.0
    var lastArrival = 0.0
    var acks: [(due: Double, at: Double, end: UInt64, key: Int)] = []
    var lastAckDue = 0.0
    var steps: [(t: Double, step: AwayVideoQuality.ProbeStep)] = []
    var targets: [(t: Double, target: AwayVideoQuality.Target)] = []
    var worstDelay = 0.0                 // the longest from a frame's encode to its acknowledgement
    var frameDelays: [(at: Double, delay: Double)] = []
    var keyDrains: [(from: Double, to: Double)] = []   // a keyframe's encode to the end of its serialization
    var trialStarts: [Double] = []
    var lastKeyAt = -100.0
    var keyEnd: UInt64 = 0
    var keySentAt = 0.0
    var lastCapture: (fps: Int, scale: Double)?
    var interruptAt: Double?
    var creditBlockAt: Double?
    var keyframeAt: Double?
    var pressureFrom: Double?            // ordinary pressure (a crowded second) from this time on
    var collapseFrom: Double?            // a live collapse from this time on
    init(link: Double, jitter: Double = 0, seed: UInt64 = 1, oneWay: Double = 0.28) {
        self.link = link; self.jitter = jitter; rng = Lcg(x: seed); self.oneWay = oneWay
    }
    var wall: Double { now + wallOffset }
    var floor: Double { oneWay * 2 }

    mutating func record(_ step: AwayVideoQuality.ProbeStep?) {
        guard let step else { return }
        steps.append((now, step))
        if let target = step.target { targets.append((now, target)) }
    }
    var keyBlocks: Bool {
        AwayVideoQuality.keyframeBlocksProbe(inFlight: acknowledged < keyEnd, sinceKeyframe: gop == nil ? nil : now - lastKeyAt)
    }
    mutating func start() {
        let was = quality.probingUpward
        if quality.armed, let target = quality.startProbe(now: wall, uptime: now, sent: sent, keyframeInFlight: keyBlocks) {
            targets.append((now, target))
        }
        if !was, quality.probingUpward { trialStarts.append(now) }
    }
    mutating func observe(interrupted: Bool = false, creditBlocked: Bool = false) {
        record(quality.observeProbe(now: wall, uptime: now, sent: sent, acknowledged: acknowledged,
                                    interrupted: interrupted, creditBlocked: creditBlocked))
    }

    mutating func run(until end: Double) {
        let tick = 0.005
        var nextFrame = now
        var nextSecond = (now + 1).rounded(.down)
        while now < end {
            now += tick
            while let ack = acks.first, ack.due <= now {
                acks.removeFirst()
                acknowledged = ack.end
                worstDelay = max(worstDelay, ack.due - ack.at)
                frameDelays.append((ack.at, ack.due - ack.at))
                quality.observeAcked([(at: ack.at + wallOffset, end: ack.end)], now: wall)
                if ack.key > 0, measureKeyframes {
                    quality.observeKeyframe(bits: ack.key * 8, transit: now - keySentAt - floor, uptime: now)
                }
                observe()
                start()
            }
            if let t = interruptAt, now >= t, quality.probingUpward { interruptAt = nil; observe(interrupted: true) }
            if let t = creditBlockAt, now >= t, quality.probingUpward { creditBlockAt = nil; observe(creditBlocked: true) }
            if now >= nextFrame {
                let target = quality.target
                let fps = Double(target.fps)
                nextFrame += 1 / fps
                let restart = lastCapture.map { $0.fps != target.fps || $0.scale != target.scale } ?? true
                lastCapture = (target.fps, target.scale)
                let forced = keyframeAt.map { now >= $0 } ?? false
                if forced { keyframeAt = nil }
                let periodic = gop.map { now - lastKeyAt >= $0 - 0.5 / fps } ?? false
                let key = forced || restart || periodic
                let keyBytes = max(50_000, Int(Double(target.bitrate) * 0.01875))
                let g = gop ?? 4
                var bytes = key ? keyBytes
                    : Int(max(128, (Double(target.bitrate) / 8 * g - Double(keyBytes)) / (fps * g - 1)) * offeredShare)
                if !key, quality.target.bitrate != quality.stableBitrate, let rate = pulseOffer { bytes = Int(rate / 8 / fps) }
                if quality.probingUpward {
                    record(quality.recordProbeFrame(bytes: bytes, keyframe: key, at: wall, now: wall, uptime: now, sent: sent))
                }
                sent += UInt64(bytes)
                if key {
                    lastKeyAt = now; keyEnd = sent; keySentAt = now
                    keyDrains.append((now, max(linkFree, now) + Double(bytes) * 8 / link))
                }
                linkFree = max(linkFree, now) + Double(bytes) * 8 / link
                lastArrival = max(lastArrival, linkFree + oneWay + (rng.unit() - 0.5) * jitter)
                lastAckDue = max(lastAckDue, lastArrival + oneWay + (rng.unit() - 0.5) * jitter)
                acks.append((lastAckDue, now, sent, key ? bytes : 0))
            }
            if quality.probingUpward { observe() }
            if now >= nextSecond {
                nextSecond += 1
                let was = quality.probingUpward
                let fps = quality.target.fps
                let pressure = pressureFrom.map { now >= $0 } ?? false
                let collapse = collapseFrom.map { now >= $0 } ?? false
                let carried = collapse ? quality.target.bitrate / 5 : min(quality.target.bitrate, Int(link))
                let target = quality.sample(offered: fps, withheld: collapse ? fps * 3 / 4 : (pressure ? fps / 2 : 0),
                                            carried: carried, queuedFor: pressure || collapse ? 1.2 : floor + 0.02,
                                            rtt: floor + 0.05, staleDelivery: collapse, rttFloor: floor, now: wall,
                                            uptime: now, keyframeInFlight: keyBlocks, sent: sent)
                if let target { targets.append((now, target)) }
                if !was, quality.probingUpward { trialStarts.append(now) }
            }
        }
    }
    var results: [AwayVideoQuality.ProbeResult] { steps.compactMap(\.step.result) }
    /// Each trial's span of encode times: its start to its verdict.
    var trialSpans: [(from: Double, to: Double)] {
        trialStarts.map { start in (start, steps.first { $0.t >= start && $0.step.result != nil }?.t ?? now) }
    }
    /// The median frame delay outside trials.
    var medianDelay: Double {
        let spans = trialSpans
        let outside = frameDelays.filter { f in !spans.contains { f.at >= $0.from && f.at <= $0.to } }.map(\.delay).sorted()
        return outside.isEmpty ? 0 : outside[outside.count / 2]
    }
    /// The longest delay of a frame encoded during a trial, start to verdict, leaving out keyframes and
    /// the frames behind one's serialization (the periodic keyframe's own cost).
    var trialPeak: Double {
        let spans = trialSpans
        return frameDelays.filter { f in
            spans.contains { f.at >= $0.from && f.at <= $0.to } && !keyDrains.contains { f.at >= $0.from && f.at < $0.to }
        }.map(\.delay).max() ?? 0
    }
    func results(after t: Double) -> [AwayVideoQuality.ProbeResult] { steps.filter { $0.t > t }.compactMap(\.step.result) }
    /// Rungs the stable target held, in order (pulses left out).
    var stableRungs: [Int] {
        var out: [Int] = []
        for (_, target) in targets where [250_000, 650_000, 1_250_000, 2_500_000, 5_000_000, 9_000_000, 15_000_000].contains(target.bitrate) {
            if out.last != target.bitrate { out.append(target.bitrate) }
        }
        return out
    }
}

func trace(_ p: LongPath) -> String {
    p.steps.compactMap { s in s.step.result.map { "\($0)@\(String(format: "%.2f", s.t))" } }.joined(separator: " ")
        + " | starts " + p.trialStarts.map { String(format: "%.1f", $0) }.joined(separator: ",")
        + " | median \(String(format: "%.3f", p.medianDelay)) trial peak \(String(format: "%.3f", p.trialPeak))"
        + " | worst \(String(format: "%.3f", p.worstDelay)) | target \(p.quality.target.bitrate) wait \(p.quality.upwardWait)"
}

// A fast link: every trial is accepted, one rung at a time, each after its pulse is acknowledged. The
// first keyframe measured the link, so the pulse is the next rung plus 40 % at the current capture.
var fastPath = LongPath(link: 20_000_000)
fastPath.run(until: 8.7)
check(fastPath.quality.probingUpward && fastPath.quality.target == .init(bitrate: 910_000, fps: 15, scale: 1),
      "a long path pulses the next rung plus 40 % at the current capture: \(fastPath.quality.target.bitrate)")
eq(fastPath.quality.probeFlightLimit, 80_762, "the pulse's flight limit is its rate over the floor and 150 ms")
let fastStart = fastPath.trialStarts.last ?? 0
check(abs((fastPath.quality.probeDeadline ?? 0) - (fastStart + 0.45)) < 0.006,
      "the pulse's end is on the monotonic clock: \(fastPath.quality.probeDeadline ?? 0) for a start at \(fastStart)")
eq(fastPath.quality.trialDrainAllowance(uptime: fastPath.now), 0.25, "a trial allows its bounded queue past staleAfter")
fastPath.run(until: 9.7)
eq(fastPath.results, [.accepted], "a link that carries the pulse accepts it")
check(fastPath.quality.target == .init(bitrate: 650_000, fps: 24, scale: 1) && fastPath.quality.upwardWait == 8,
      "an accepted trial commits the next rung with its own capture, and the wait stays 8 s")
eq(fastPath.quality.trialDrainAllowance(uptime: fastPath.now), 0.25, "and so does its drain cooldown")
eq(fastPath.quality.trialDrainAllowance(uptime: fastPath.now + 2.6), 0, "but nothing after it")
fastPath.run(until: 40)
eq(fastPath.quality.target.bitrate, 5_000_000, "a 20 Mbit/s path climbs a rung per trial (0.65, 1.25, 2.5, 5)")

// A1: on a slow link a failed pulse may add only its byte budget over the rate the link has shown, so
// its queue stays inside the stale-video allowance; the rung holds and the wait keeps growing.
for (link, oneWay, rungs) in [(300_000.0, 0.28, [250_000]), (400_000, 0.28, [250_000]), (650_000, 0.28, [250_000]),
                              (1_700_000, 0.28, [250_000, 650_000, 1_250_000]), (2_000_000, 0.28, [250_000, 650_000, 1_250_000]),
                              (2_000_000, 0.2875, [250_000, 650_000, 1_250_000])] {
    var path = LongPath(link: link, oneWay: oneWay)
    path.run(until: 180)
    let name = "\(Int(link / 1000)) kbit/s at \(Int(oneWay * 2000)) ms"
    eq(path.stableRungs, rungs, "\(name): the stable rungs held, never one below")
    let excess = path.trialPeak - path.medianDelay
    check(excess <= 0.37, "\(name): a failed trial's frames wait at most 370 ms more: \(excess)")
    check(path.trialPeak <= 1 + AwayVideoQuality.excessBudget,
          "\(name): no trial frame outlives staleAfter and the trial's allowance: \(path.trialPeak)")
    let settled = path.steps.last { $0.step.result == .accepted }?.t ?? 0
    let failed = path.trialStarts.filter { $0 > settled }
    let gaps = zip(failed.dropFirst(), failed).map { $0 - $1 }.filter { $0 > 5 }
    check(gaps.count >= 2 && zip(gaps.dropFirst(), gaps).allSatisfy { $0 > $1 * 1.5 },
          "\(name): the wait between failed trials keeps growing: \(gaps.map { Int($0) })")
    check(path.quality.upwardWait > AwayVideoQuality.downstepWait, "\(name): the wait passes 60 s: \(path.quality.upwardWait)")
}
// The same under ±60 ms jitter (20 seeds each): a trial the jitter makes look carried raises the bound,
// never past the budget over what the link carried.
for (link, oneWay) in [(400_000.0, 0.28), (1_000_000, 0.28), (2_000_000, 0.28), (2_000_000, 0.2875)] {
    var worstExcess = 0.0, below = 0
    for seed in 1...20 as ClosedRange<UInt64> {
        var path = LongPath(link: link, jitter: 0.06, seed: seed, oneWay: oneWay)
        path.run(until: 120)
        worstExcess = max(worstExcess, path.trialPeak - path.medianDelay)
        if zip(path.stableRungs.dropFirst(), path.stableRungs).contains(where: { $0 < $1 }) { below += 1 }
    }
    let name = "\(Int(link / 1000)) kbit/s at \(Int(oneWay * 2000)) ms ±60 ms"
    check(worstExcess <= 0.37, "\(name): a failed trial's frames wait at most 370 ms more: \(worstExcess)")
    eq(below, 0, "\(name): no step below a stable rung")
}
var slowest = LongPath(link: 300_000)
slowest.run(until: 10.5)
let slowPulse = slowest.targets.map(\.target.bitrate).filter { $0 > 250_000 }.first ?? 0
check(slowPulse > 250_000 && slowPulse <= Int(250_000 * (1 + 0.25 / 0.45)) + 1,
      "a link the keyframes showed slow is pulsed at most 0.25 s of excess over the stable rate: \(slowPulse)")

// The known rate: the stable rung, or 0.8 of the slower of the last two keyframes' delivery rates (a
// transit under 30 ms read as 30 ms) for 12 s, or a trial's measure for 20 s.
var known = AwayVideoQuality(ceiling: ceiling, compact: true)
eq(known.knownRate(uptime: 0), 250_000, "with nothing measured the known rate is the stable rung")
known.observeKeyframe(bits: 400_000, transit: 0.2, uptime: 1)
known.observeKeyframe(bits: 400_000, transit: 0.1, uptime: 2)
eq(known.knownRate(uptime: 3), 1_600_000, "0.8 of the slower of the last two keyframes")
known.observeKeyframe(bits: 400_000, transit: 0.001, uptime: 4)
eq(known.knownRate(uptime: 5), 3_200_000, "only the last two count, and a 1 ms transit reads as 30 ms at most")
eq(known.knownRate(uptime: 16.5), 250_000, "a keyframe measure lasts 12 s")

// The byte budget holds even when the encoder overshoots the pulse threefold: the pulse ends early.
var overshoot = LongPath(link: 400_000)
overshoot.pulseOffer = 3 * 388_888
overshoot.run(until: 60)
let overshootEnds = zip(overshoot.trialSpans, overshoot.trialStarts).compactMap { span, start in
    overshoot.steps.first { $0.t > start && $0.step.target?.bitrate == 250_000 }.map { $0.t - start }
}
check(!overshootEnds.isEmpty && overshootEnds.allSatisfy { $0 < 0.3 },
      "a pulse past its byte budget ends early: \(overshootEnds.map { String(format: "%.2f", $0) })")
check(overshoot.trialPeak - overshoot.medianDelay <= 0.37,
      "and its queue stays bounded: \(overshoot.trialPeak - overshoot.medianDelay)")

// With no keyframe measure (still content) the pulse starts bounded by the stable rate; each trial the
// link carries raises the bound until the next rung's full pulse is accepted.
var staged = LongPath(link: 20_000_000)
staged.gop = nil
staged.measureKeyframes = false
staged.run(until: 14)
let stagedPulses = staged.targets.map(\.target.bitrate).filter { ![250_000, 650_000].contains($0) }
check(staged.results.first == .raised && staged.results.contains(.accepted) && !staged.results.contains(.congested),
      "without a keyframe measure the trials raise the bound, then accept: \(staged.results)")
check(zip(stagedPulses.dropFirst(), stagedPulses).allSatisfy { $0 > $1 }, "each raised pulse is larger: \(stagedPulses)")
eq(staged.quality.target.bitrate, 650_000, "and the rung is committed by 14 s")

// A 2 Mbit/s link from 1.25: the pulse to 2.5 queues; the trial fails, the rung stays, the wait doubles.
var slowPath = LongPath(link: 2_000_000)
slowPath.run(until: 26)
eq(slowPath.quality.target.bitrate, 1_250_000, "a 2 Mbit/s path climbs to 1.25 Mbit/s")
let slowResults = slowPath.results.count
slowPath.run(until: 29)
eq(Array(slowPath.results.dropFirst(slowResults)), [.congested], "a 2 Mbit/s link fails the 2.5 Mbit/s trial")
eq(slowPath.quality.probeFlightLimit, nil, "no flight limit once the trial is decided")
check(slowPath.quality.target.bitrate == 1_250_000 && slowPath.quality.upwardWait == 16,
      "a failed trial keeps the stable rung and doubles the wait to 16 s")
let slowStart = slowPath.trialStarts.last ?? 0
let slowStepBack = slowPath.targets.first { $0.t > slowStart && $0.target.bitrate == 1_250_000 }.map { $0.t - slowStart }
check(slowStepBack.map { $0 < 2 } ?? false, "the encoder is back at the stable rung within 2 s of the pulse: \(slowStepBack ?? -1)")

// A link exactly at the next rung fails: committing it would queue without bound.
var atRung = LongPath(link: 650_000)
atRung.run(until: 11)
eq(atRung.results, [.congested], "a link no faster than the next rung fails the trial")
eq(atRung.quality.target.bitrate, 250_000, "and the stable rung holds")

// A2: the last promotion still has headroom: the pulse may pass the ceiling for its 0.45 s, so a link at
// 0.86–1.0 of the ceiling is not committed to it, while a faster one still reaches it.
let lowCeiling = AwayVideoQuality.Target(bitrate: 1_000_000, fps: 30, scale: 1)
for share in [0.86, 0.9, 0.95, 1.0] {
    var near = LongPath(link: 1_000_000 * share)
    near.quality = AwayVideoQuality(ceiling: lowCeiling, compact: true)
    near.run(until: 120)
    eq(near.stableRungs, [250_000, 650_000], "a link at \(share) of the ceiling is not promoted to it")
}
var aboveCeiling = LongPath(link: 2_000_000)
aboveCeiling.quality = AwayVideoQuality(ceiling: lowCeiling, compact: true)
aboveCeiling.run(until: 20)
check(aboveCeiling.targets.contains { $0.target.bitrate > 1_000_000 }, "the last pulse passes the ceiling")
eq(aboveCeiling.quality.target, lowCeiling, "a link well above the ceiling still reaches it")

// The verdict's deadline (monotonic): a pulse whose frames are not acknowledged within the floor and
// 500 ms failed.
var silent = LongPath(link: 20_000_000)
silent.run(until: 8.7)
let silentStart = silent.trialStarts.last ?? 0
silent.acks.removeAll()
silent.link = 1          // nothing more crosses
silent.run(until: silentStart + 0.45 + 0.56 + 0.5 - 0.05)
eq(silent.results, [], "no verdict before the deadline")
silent.run(until: silentStart + 0.45 + 0.56 + 0.5 + 0.05)
eq(silent.results, [.congested], "the deadline without the pulse's acknowledgement fails the trial")

// VBR: an encoder that makes half its target did not test the rung: inconclusive, no doubling.
var vbr = LongPath(link: 20_000_000)
vbr.run(until: 8.4)
vbr.offeredShare = 0.5
vbr.run(until: 9.8)
eq(vbr.results, [.inconclusive], "a pulse offered at half its target is inconclusive")
check(vbr.quality.target.bitrate == 250_000 && vbr.quality.upwardWait == 8,
      "an inconclusive trial keeps the stable rung and does not double the wait")

// A3: an encoder that makes 0.7–1.1 of the next rung on a link at 0.77–0.95 of it never promotes it
// (100 seeds each, ±60 ms jitter; even seeds without periodic keyframes).
var vbrPromotions = 0
for offered in [0.7, 0.9, 1.0, 1.1] {
    for share in [0.77, 0.85, 0.9, 0.95] {
        for seed in 1...100 as ClosedRange<UInt64> {
            var path = LongPath(link: 650_000 * share, jitter: 0.06, seed: seed)
            if seed % 2 == 0 { path.gop = nil }
            path.pulseOffer = 650_000 * offered
            path.run(until: 45)
            if path.results.contains(.accepted) || path.quality.target.bitrate > 250_000 { vbrPromotions += 1 }
        }
    }
}
eq(vbrPromotions, 0, "VBR at 0.7–1.1 of the next rung never promotes a link below it (1,600 runs)")

// A lock or background pause during the pulse: inconclusive, back to the stable rung at once.
var locked = LongPath(link: 20_000_000)
locked.interruptAt = 8.7
locked.run(until: 9.8)
eq(locked.results, [.inconclusive], "an interrupted trial is inconclusive")
check(locked.targets.contains { $0.target.bitrate == 250_000 && $0.t < 8.75 } && locked.quality.upwardWait == 8,
      "an interrupted trial returns the stable rung at once and does not double the wait")

// The flight limit holding a pulse frame: congested at once.
var blocked = LongPath(link: 20_000_000)
blocked.creditBlockAt = 8.65
blocked.run(until: 9.8)
eq(blocked.results, [.congested], "a pulse frame held at the flight limit fails the trial")
check(blocked.targets.contains { $0.target.bitrate == 250_000 && $0.t < 8.7 }, "and the stable rung returns at once")

// A keyframe during the pulse ends it; with too little of the pulse measured, the trial is retried.
var keyed = LongPath(link: 20_000_000)
keyed.keyframeAt = 8.66
keyed.run(until: 8.7)
check(keyed.quality.target.bitrate == 250_000, "a keyframe ends the pulse at once")
keyed.run(until: 9.6)
eq(keyed.results, [.inconclusive], "a pulse cut short by a keyframe is inconclusive")
check(keyed.quality.armed || keyed.quality.probingUpward, "and the trial is armed again")
keyed.run(until: 11.5)
eq(keyed.results, [.inconclusive, .accepted], "the retried trial decides")

// A4: a live collapse during a trial does not wait for its verdict: the pulse rolls back with the step
// down. Ordinary pressure leaves the trial running.
var collapsing = LongPath(link: 2_000_000)
collapsing.run(until: 26)
while !collapsing.quality.probingUpward, collapsing.now < 60 { collapsing.run(until: collapsing.now + 0.01) }
let ordinary = collapsing.quality.sample(offered: 30, withheld: 15, carried: 1_000_000, queuedFor: 1.2, rtt: 0.61,
                                         rttFloor: 0.56, now: collapsing.wall, uptime: collapsing.now, sent: collapsing.sent)
check(ordinary == nil && collapsing.quality.probingUpward, "ordinary pressure does not cut a trial short")
let collapsed = collapsing.quality.sample(offered: 30, withheld: 25, carried: 150_000, queuedFor: 1.2, rtt: 0.61,
                                          staleDelivery: true, rttFloor: 0.56, now: collapsing.wall,
                                          uptime: collapsing.now, sent: collapsing.sent)
check(!collapsing.quality.probingUpward && (collapsed?.bitrate ?? .max) < 1_250_000,
      "a collapse mid-trial ends it and steps below the stable rung at once: \(collapsed?.bitrate ?? -1)")

// A4: a wall clock stepped back mid-trial makes it inconclusive at once, and later trials go on.
var stepped = LongPath(link: 20_000_000)
stepped.run(until: 8.7)
check(stepped.quality.probingUpward, "a trial is running")
stepped.wallOffset -= 5
stepped.run(until: 8.72)
eq(stepped.results, [.inconclusive], "a wall clock stepped back mid-trial makes it inconclusive at once")
eq(stepped.quality.upwardWait, 8, "without doubling the wait")
stepped.run(until: 30)
check(stepped.results.contains(.accepted) && stepped.quality.target.bitrate >= 1_250_000,
      "and the trials go on: \(stepped.results), \(stepped.quality.target.bitrate)")

// No downstep from ordinary pressure while a failed pulse's queue drains; a live collapse still steps down.
var drain = LongPath(link: 2_000_000)
drain.run(until: 26)
while drain.results.count < 3, drain.now < 60 { drain.run(until: drain.now + 0.01) }
eq(drain.results.last, .congested, "the 2.5 Mbit/s trial on 2 Mbit/s failed")
let verdictAt = drain.now
drain.pressureFrom = verdictAt + 0.05
drain.run(until: verdictAt + 2.3)
check(drain.quality.target.bitrate == 1_250_000, "ordinary pressure within 2.5 s of a verdict leaves 1.25 Mbit/s")
var drain3 = LongPath(link: 2_000_000)
drain3.run(until: 26)
while drain3.results.count < 3, drain3.now < 60 { drain3.run(until: drain3.now + 0.01) }
drain3.collapseFrom = drain3.now + 0.3
drain3.run(until: drain3.now + 1.4)
check(drain3.quality.target.bitrate < 1_250_000, "a live collapse steps down even in the cooldown")

// Jitter: ±60 ms (±30 ms each way) neither fails a link that carries the pulse nor passes one at the rung,
// and a fast link climbs to the ceiling without one failed trial.
var falseFails = 0, falsePasses = 0
for seed in 1...200 as ClosedRange<UInt64> {
    var fast = LongPath(link: 20_000_000, jitter: 0.06, seed: seed)
    fast.run(until: 12)
    if fast.results.contains(.congested) || fast.quality.target.bitrate < 650_000 { falseFails += 1 }
    var flat = LongPath(link: 650_000, jitter: 0.06, seed: seed)
    flat.run(until: 40)
    if flat.results.contains(.accepted) || flat.quality.target.bitrate > 250_000 { falsePasses += 1 }
}
var jitterClimbs = 0
for seed in 1...60 as ClosedRange<UInt64> {
    var fast = LongPath(link: 20_000_000, jitter: 0.06, seed: seed)
    fast.run(until: 60)
    if !fast.results.contains(.congested) && fast.quality.target == ceiling { jitterClimbs += 1 }
}
eq(jitterClimbs, 60, "under ±60 ms jitter a 20 Mbit/s link reaches the ceiling in 60 s without a failed trial (60 seeds)")
eq(falseFails, 0, "under ±60 ms jitter a link that carries the pulse is promoted by 12 s (200 seeds)")
eq(falsePasses, 0, "under ±60 ms jitter a link at the next rung is never promoted (200 seeds)")

// Jitter moves the one delay the verdict reads by about the spread before the pulse (high-rtt-5m-jit60,
// seed 1, 2026-11-25: after a raised trial a 7 Mbit/s pulse on a 5 Mbit/s link read 5.25 and committed the
// 5 Mbit/s rung, whose queue stood for 82 s). A promotion needs the reading with the spread added, so a
// link at the next rung is never promoted to it, from any rung. Before, 17, 10 and 5 of these 1,000 seeds
// were, and these five were at 5 Mbit/s.
for seed in [34, 159, 205, 211, 234] as [UInt64] {
    var atNext = LongPath(link: 5_000_000, jitter: 0.06, seed: seed)
    atNext.run(until: 125)
    eq(atNext.stableRungs.last, 2_500_000, "±60 ms jitter, seed \(seed): a 5 Mbit/s link keeps the 2.5 Mbit/s rung")
}
for link in [1_250_000.0, 2_500_000, 5_000_000] {
    var promoted = 0
    for seed in 1...1000 as ClosedRange<UInt64> {
        var atNext = LongPath(link: link, jitter: 0.06, seed: seed)
        atNext.run(until: 125)
        if atNext.stableRungs.contains(where: { Double($0) >= link }) { promoted += 1 }
    }
    eq(promoted, 0, "under ±60 ms jitter a \(link / 1e6) Mbit/s link is never promoted to a rung at its rate (1,000 seeds)")
}
// A verdict only the reading without the spread passes is open: its trial is repeated at once, never twice
// in a row (10 Mbit/s, the 9 Mbit/s rung within its reach).
var reopenedAtOnce = 0, twiceInARow = 0
for seed in 1...300 as ClosedRange<UInt64> {
    var near = LongPath(link: 10_000_000, jitter: 0.06, seed: seed)
    near.run(until: 125)
    let verdicts = near.steps.filter { $0.step.result != nil }
    for (i, v) in verdicts.enumerated() where v.step.result == .inconclusive {
        guard let again = near.trialStarts.first(where: { $0 > v.t }), again - v.t < 1.5 else { continue }
        reopenedAtOnce += 1
        guard i + 1 < verdicts.count, verdicts[i + 1].step.result == .inconclusive,
              let third = near.trialStarts.first(where: { $0 > verdicts[i + 1].t }) else { continue }
        if third - verdicts[i + 1].t < 1.5 { twiceInARow += 1 }
    }
}
check(reopenedAtOnce > 50, "an open verdict's trial is repeated at once: \(reopenedAtOnce) times in 300 seeds")
eq(twiceInARow, 0, "but never twice in a row")
// Without jitter the spread is nothing: the verdict reads as before.
var steady = LongPath(link: 5_000_000)
steady.run(until: 125)
eq(steady.stableRungs, [250_000, 650_000, 1_250_000, 2_500_000], "a steady 5 Mbit/s link climbs to 2.5 Mbit/s and holds it")
check(!steady.results.contains(.inconclusive), "and no trial on it is left open: \(steady.results)")

// Past a 575 ms floor (ViewerCredit's 0.6 s feedback cap) there is no trial and no increase: the base rule.
for oneWay in [0.35, 0.4] {
    var far = LongPath(link: 20_000_000, oneWay: oneWay)
    far.run(until: 120)
    check(far.trialStarts.isEmpty && far.quality.target.bitrate == 250_000,
          "a \(Int(oneWay * 2000)) ms floor runs no trial and keeps the stable rung: \(far.trialStarts.count) trials")
}
// A floor that settles below 575 ms after the first acknowledgements (jitter) does not restart the clean
// seconds: the trial follows as soon as it does.
var settling = AwayVideoQuality(ceiling: ceiling, compact: true)
for t in 1...9 {
    _ = settling.sample(offered: 15, withheld: 0, carried: 250_000, queuedFor: 0.62, rtt: 0.64, rttFloor: 0.6, now: Double(t))
}
check(!settling.armed && !settling.probingUpward, "no trial at a 600 ms floor")
_ = settling.sample(offered: 15, withheld: 0, carried: 250_000, queuedFor: 0.58, rtt: 0.6, rttFloor: 0.56, now: 10)
check(settling.armed || settling.probingUpward, "the clean seconds at a 600 ms floor count once it settles to 560 ms")
let pacingSource = (try? String(contentsOfFile: "Sources/SillHost/FramePacing.swift", encoding: .utf8)) ?? ""
check(pacingSource.contains("min(max(rtt + 0.025, jitterFloor, 0.035), 0.6)") && AwayVideoQuality.longestTrialFloor == 0.6 - 0.025,
      "the longest trial floor is ViewerCredit's feedback cap less its 25 ms")

// Below the 360 ms floor there is no trial: the ladder steps up directly, as before.
var shortPath = AwayVideoQuality(ceiling: ceiling, compact: true)
var direct: AwayVideoQuality.Target?
for t in 1...8 {
    direct = shortPath.sample(offered: 15, withheld: 0, carried: 250_000, queuedFor: 0.3, rtt: 0.31, rttFloor: 0.3, now: Double(t))
}
check(direct?.bitrate == 650_000 && !shortPath.probingUpward, "a 300 ms floor steps up without a trial")

// The encoder's periodic keyframe: a pulse waits for one in flight, and for one due within 0.7 s. The
// encoder's interval in frames is the judge's in seconds.
check(AwayVideoQuality.keyframeBlocksProbe(inFlight: true, sinceKeyframe: 1), "a keyframe in flight blocks a pulse")
check(!AwayVideoQuality.keyframeBlocksProbe(inFlight: false, sinceKeyframe: 2), "2 s after a keyframe a pulse may start")
check(AwayVideoQuality.keyframeBlocksProbe(inFlight: false, sinceKeyframe: 3.5), "0.5 s before the next keyframe it may not")
check(!AwayVideoQuality.keyframeBlocksProbe(inFlight: false, sinceKeyframe: 6), "an overdue keyframe (still content) blocks nothing")
eq(AwayVideoQuality.keyframeIntervalFrames(fps: 60), 240, "the encoder's keyframe interval is 4 s of frames at 60 fps")
eq(AwayVideoQuality.keyframeIntervalFrames(fps: 30), 120, "and at 30 fps")
let encoderSource = (try? String(contentsOfFile: "Sources/SillHost/HEVCEncoder.swift", encoding: .utf8)) ?? ""
check(encoderSource.contains("MaxKeyFrameInterval") && encoderSource.contains("AwayVideoQuality.keyframeIntervalFrames(fps:"),
      "HEVCEncoder takes its keyframe interval from the judge")

print(failures == 0 ? "link-judge: all passed" : "link-judge: \(failures) FAILED")
exit(failures == 0 ? 0 : 1)
