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
// bottleneck.py (order kept downstream, ±J/2 each way), one frame per 1/fps at the encoder's target, every
// frame acknowledged when it has crossed and its acknowledgement has come back.
struct Lcg { var x: UInt64; mutating func unit() -> Double { x = x &* 6364136223846793005 &+ 1442695040888963407; return Double(x >> 11) / Double(1 << 53) } }
struct LongPath {
    var quality = AwayVideoQuality(ceiling: ceiling, compact: true)
    var link: Double                     // bits per second
    var jitter = 0.0                     // ±jitter/2 each way
    var rng = Lcg(x: 1)
    var offeredShare = 1.0               // what the encoder makes of its target (VBR)
    var now = 0.0
    var sent: UInt64 = 0
    var acknowledged: UInt64 = 0
    var linkFree = 0.0
    var lastArrival = 0.0
    var acks: [(due: Double, at: Double, end: UInt64)] = []
    var lastAckDue = 0.0
    var steps: [AwayVideoQuality.ProbeStep] = []
    var targets: [(t: Double, target: AwayVideoQuality.Target)] = []
    var worstDelay = 0.0
    var trialsStarted = 0
    var interruptAt: Double?
    var creditBlockAt: Double?
    var keyframeAt: Double?
    var pressureFrom: Double?            // ordinary pressure (a crowded second) from this time on
    var collapseFrom: Double?            // a live collapse from this time on
    init(link: Double, jitter: Double = 0, seed: UInt64 = 1) { self.link = link; self.jitter = jitter; rng = Lcg(x: seed) }

    mutating func record(_ step: AwayVideoQuality.ProbeStep?) {
        guard let step else { return }
        steps.append(step)
        if let target = step.target { targets.append((now, target)) }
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
                quality.observeAcked([(at: ack.at, end: ack.end)], now: ack.due)
                record(quality.observeProbe(now: now, sent: sent, acknowledged: acknowledged, interrupted: false))
            }
            if let t = interruptAt, now >= t, quality.probingUpward {
                interruptAt = nil
                record(quality.observeProbe(now: now, sent: sent, acknowledged: acknowledged, interrupted: true))
            }
            if let t = creditBlockAt, now >= t, quality.probingUpward {
                creditBlockAt = nil
                record(quality.observeProbe(now: now, sent: sent, acknowledged: acknowledged, interrupted: false,
                                            creditBlocked: true))
            }
            if now >= nextFrame {
                let fps = Double(quality.target.fps)
                nextFrame += 1 / fps
                let key = keyframeAt.map { now >= $0 } ?? false
                if key { keyframeAt = nil }
                let bytes = key ? 50_000 : Int(Double(quality.target.bitrate) / 8 / fps * offeredShare)
                if quality.probingUpward {
                    record(quality.recordProbeFrame(bytes: bytes, keyframe: key, at: now, now: now, sent: sent))
                }
                sent += UInt64(bytes)
                linkFree = max(linkFree, now) + Double(bytes) * 8 / link
                lastArrival = max(lastArrival, linkFree + 0.28 + (rng.unit() - 0.5) * jitter)
                lastAckDue = max(lastAckDue, lastArrival + 0.28 + (rng.unit() - 0.5) * jitter)
                acks.append((lastAckDue, now, sent))
            }
            if quality.probingUpward {
                record(quality.observeProbe(now: now, sent: sent, acknowledged: acknowledged, interrupted: false))
            }
            if now >= nextSecond {
                nextSecond += 1
                let wasProbing = quality.probingUpward
                let fps = quality.target.fps
                let pressure = pressureFrom.map { now >= $0 } ?? false
                let collapse = collapseFrom.map { now >= $0 } ?? false
                let carried = collapse ? quality.target.bitrate / 5 : min(quality.target.bitrate, Int(link))
                let target = quality.sample(offered: fps, withheld: collapse ? fps * 3 / 4 : (pressure ? fps / 2 : 0),
                                            carried: carried, queuedFor: pressure || collapse ? 1.2 : 0.58, rtt: 0.61,
                                            staleDelivery: collapse, rttFloor: 0.56, now: now, sent: sent)
                if let target { targets.append((now, target)) }
                if !wasProbing, quality.probingUpward { trialsStarted += 1 }
            }
        }
    }
    var results: [AwayVideoQuality.ProbeResult] { steps.compactMap(\.result) }
}

// A fast link: every trial is accepted, one rung at a time, each after its pulse is acknowledged.
var fastPath = LongPath(link: 20_000_000)
fastPath.run(until: 8.2)
check(fastPath.quality.probingUpward && fastPath.quality.target == .init(bitrate: 812_500, fps: 15, scale: 1),
      "a long path pulses the next rung plus a quarter at the current capture: \(fastPath.quality.target.bitrate)")
eq(fastPath.quality.probeFlightLimit, 72_109, "the pulse's flight limit is its rate over the floor and 150 ms")
fastPath.run(until: 9.5)
eq(fastPath.results, [.accepted], "a link that carries the pulse accepts it")
check(fastPath.quality.target == .init(bitrate: 650_000, fps: 24, scale: 1) && fastPath.quality.upwardWait == 8,
      "an accepted trial commits the next rung with its own capture, and the wait stays 8 s")
fastPath.run(until: 40)
eq(fastPath.quality.target.bitrate, 5_000_000, "a 20 Mbit/s path climbs a rung per trial (0.65, 1.25, 2.5, 5)")

// A 2 Mbit/s link from 1.25: the 3.125 Mbit/s pulse queues; the trial fails, the rung stays, the wait doubles.
var slowPath = LongPath(link: 2_000_000)
slowPath.run(until: 24.9)
eq(slowPath.quality.target.bitrate, 1_250_000, "a 2 Mbit/s path climbs to 1.25 Mbit/s")
let slowResults = slowPath.results.count
slowPath.worstDelay = 0
slowPath.run(until: 27)
eq(Array(slowPath.results.dropFirst(slowResults)), [.congested], "a 2 Mbit/s link fails the 2.5 Mbit/s trial")
eq(slowPath.quality.probeFlightLimit, nil, "no flight limit once the trial is decided")
check(slowPath.quality.target.bitrate == 1_250_000 && slowPath.quality.upwardWait == 16,
      "a failed trial keeps the stable rung and doubles the wait to 16 s")
check(slowPath.worstDelay < 0.56 + 0.30, "a failed pulse adds under 300 ms to the oldest frame: \(slowPath.worstDelay)")
let slowStepBack = slowPath.targets.last { $0.target.bitrate == 1_250_000 }.map { $0.t }
check(slowStepBack.map { $0 - 25 < 2 } ?? false, "the encoder is back at the stable rung within 2 s of the pulse")

// A link exactly at the next rung fails: committing it would queue without bound.
var atRung = LongPath(link: 650_000)
atRung.run(until: 10)
eq(atRung.results, [.congested], "a link no faster than the next rung fails the trial")
eq(atRung.quality.target.bitrate, 250_000, "and the stable rung holds")

// The ceiling clamps the pulse.
var lowCeiling = LongPath(link: 20_000_000)
lowCeiling.quality = AwayVideoQuality(ceiling: .init(bitrate: 1_000_000, fps: 30, scale: 1), compact: true)
lowCeiling.run(until: 16.2)
check(lowCeiling.quality.probingUpward && lowCeiling.quality.target.bitrate == 1_000_000,
      "the pulse never exceeds the viewer's ceiling: \(lowCeiling.quality.target.bitrate)")

// The verdict's deadline: a pulse whose frames are not acknowledged within the floor and 500 ms failed.
var silent = LongPath(link: 20_000_000)
silent.run(until: 8.3)
silent.acks.removeAll()
silent.link = 1          // nothing more crosses
silent.run(until: 8.45 + 0.56 + 0.5 - 0.05)
eq(silent.results, [], "no verdict before the deadline")
silent.run(until: 8.45 + 0.56 + 0.5 + 0.05)
eq(silent.results, [.congested], "the deadline without the pulse's acknowledgement fails the trial")

// VBR: an encoder that makes half its target did not test the rung: inconclusive, no doubling.
var vbr = LongPath(link: 20_000_000)
vbr.run(until: 7.9)
vbr.offeredShare = 0.5
vbr.run(until: 9.5)
eq(vbr.results, [.inconclusive], "a pulse offered at half the next rung is inconclusive")
check(vbr.quality.target.bitrate == 250_000 && vbr.quality.upwardWait == 8,
      "an inconclusive trial keeps the stable rung and does not double the wait")

// A lock or background pause during the pulse: inconclusive, back to the stable rung at once.
var locked = LongPath(link: 20_000_000)
locked.interruptAt = 8.2
locked.run(until: 9.5)
eq(locked.results, [.inconclusive], "an interrupted trial is inconclusive")
check(locked.targets.contains { $0.target.bitrate == 250_000 && $0.t < 8.25 } && locked.quality.upwardWait == 8,
      "an interrupted trial returns the stable rung at once and does not double the wait")

// The flight limit holding a pulse frame: congested at once.
var blocked = LongPath(link: 20_000_000)
blocked.creditBlockAt = 8.15
blocked.run(until: 9.5)
eq(blocked.results, [.congested], "a pulse frame held at the flight limit fails the trial")
check(blocked.targets.contains { $0.target.bitrate == 250_000 && $0.t < 8.2 }, "and the stable rung returns at once")

// A keyframe during the pulse ends it; with too little of the pulse measured, the trial is retried.
var keyed = LongPath(link: 20_000_000)
keyed.keyframeAt = 8.1
keyed.run(until: 8.15)
check(keyed.quality.probingUpward && keyed.quality.target.bitrate == 250_000, "a keyframe ends the pulse at once")
keyed.run(until: 9.0)
eq(keyed.results, [.inconclusive], "a pulse cut short by a keyframe is inconclusive")
check(keyed.quality.armed || keyed.quality.probingUpward, "and the trial is armed again")
keyed.run(until: 10.5)
eq(keyed.results, [.inconclusive, .accepted], "the retried trial decides")

// No downstep from ordinary pressure while a failed pulse's queue drains; a live collapse still steps down.
var drain = LongPath(link: 650_000)
drain.pressureFrom = 9.2
drain.run(until: 11.3)
eq(drain.results, [.congested], "the trial at the link's rate failed")
check(!drain.targets.contains { $0.t > 9 && $0.target.bitrate < 250_000 } && drain.quality.target.bitrate == 250_000,
      "no downstep below the stable rung during the drain cooldown")
var drain2 = LongPath(link: 2_000_000)
drain2.run(until: 26.1)
eq(drain2.results.last, .congested, "the 2.5 Mbit/s trial on 2 Mbit/s failed")
drain2.pressureFrom = 26.2
drain2.run(until: 28.4)
check(drain2.quality.target.bitrate == 1_250_000, "ordinary pressure within 2.5 s of a verdict leaves 1.25 Mbit/s")
var drain3 = LongPath(link: 2_000_000)
drain3.run(until: 26.1)
drain3.collapseFrom = 26.5
drain3.run(until: 27.1)
check(drain3.quality.target.bitrate < 1_250_000, "a live collapse steps down even in the cooldown")

// Jitter: ±60 ms (±30 ms each way) neither fails a link that carries the pulse nor passes one at the rung.
var falseFails = 0, falsePasses = 0
for seed in 1...100 as ClosedRange<UInt64> {
    var fast = LongPath(link: 20_000_000, jitter: 0.06, seed: seed)
    fast.run(until: 9.6)
    if fast.results != [.accepted] { falseFails += 1 }
    var flat = LongPath(link: 650_000, jitter: 0.06, seed: seed)
    flat.run(until: 9.6)
    if flat.results != [.congested] { falsePasses += 1 }
}
eq(falseFails, 0, "under ±60 ms jitter a link that carries the pulse never fails it (100 seeds)")
eq(falsePasses, 0, "under ±60 ms jitter a link at the next rung never passes (100 seeds)")

// Below the 360 ms floor there is no trial: the ladder steps up directly, as before.
var shortPath = AwayVideoQuality(ceiling: ceiling, compact: true)
var direct: AwayVideoQuality.Target?
for t in 1...8 {
    direct = shortPath.sample(offered: 15, withheld: 0, carried: 250_000, queuedFor: 0.3, rtt: 0.31, rttFloor: 0.3, now: Double(t))
}
check(direct?.bitrate == 650_000 && !shortPath.probingUpward, "a 300 ms floor steps up without a trial")

// The encoder's periodic keyframe: a pulse waits for one in flight, and for one due within 0.7 s.
check(AwayVideoQuality.keyframeBlocksProbe(inFlight: true, sinceKeyframe: 1), "a keyframe in flight blocks a pulse")
check(!AwayVideoQuality.keyframeBlocksProbe(inFlight: false, sinceKeyframe: 2), "2 s after a keyframe a pulse may start")
check(AwayVideoQuality.keyframeBlocksProbe(inFlight: false, sinceKeyframe: 3.5), "0.5 s before the next keyframe it may not")
check(!AwayVideoQuality.keyframeBlocksProbe(inFlight: false, sinceKeyframe: 6), "an overdue keyframe (still content) blocks nothing")

print(failures == 0 ? "link-judge: all passed" : "link-judge: \(failures) FAILED")
exit(failures == 0 ? 0 : 1)
