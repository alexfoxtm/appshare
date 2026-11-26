import Foundation
import StreamProtocol

/// How the link to one device keeps up (docs/remote-bundle-plan.md §6), judged once a second from
/// what the host did for it: fine, behind ("the link can't carry this quality") or stalled (nothing
/// gets through either way). Every device is judged, at home too; the host only counts, and nothing
/// it sends or drops changes. Pure (Foundation and StreamProtocol's QualityPreset), checked with
/// swiftc (Tests/checks/link-judge).
///
/// `.contentProcessed` comes once a message has been taken whole, so a 1.6 MB keyframe crossing
/// 2 Mbps can show as seconds of nothing taken, then all of it, though the link carried it
/// throughout: stalled needs the device silent too, and the carried rate is a mean.
struct LinkJudge {
    enum State: Equatable { case fine, behind, stalled }

    /// One second of what the host did for the device.
    struct Second: Equatable {
        /// Frames sent to it.
        var sent: Int
        /// Frames withheld from it: dropped, or skipped while it waited for a keyframe. Not those
        /// before its first keyframe since it connected or the stream changed: that wait is the
        /// connect or a restart, not the link (the host leaves them out).
        var withheld: Int
        /// Bytes its connection took (`.contentProcessed`).
        var taken: Int
        /// Bytes waiting at the second's end.
        var waiting: Int
        /// Anything came from the device in the second (it pings every 0.25 s).
        var heard: Bool
    }

    /// A report: the state, what the second that judged it saw, and the carried rate as it stands.
    struct Verdict: Equatable {
        var state: State
        var withheld: Int
        /// Frames offered in that second: sent and withheld.
        var offered: Int
        var carriedKbps: Int?
        var waiting: Int
        /// Fine because the stream restarted (`reset`), not because the link recovered: the host
        /// clears the report without a line.
        var reset: Bool
    }

    /// Behind: `shortToBehind` of the last `window` seconds short. Fine again: `cleanToFine` seconds
    /// in a row not short. Stalled: `stallSeconds` in a row with bytes waiting, none taken and nothing
    /// heard.
    static let window = 5, shortToBehind = 3, cleanToFine = 5, stallSeconds = 3
    /// The carried rate: over the last `window` seconds that ended with at least `measureWaiting`
    /// bytes waiting (the link, not the stream, set the pace), needing `measureNeeded` of them.
    static let measureWaiting = 16 * 1024, measureNeeded = 3
    /// A suggestion fits in this share of what the link carried.
    static let headroom = 0.7
    /// During a spell the carried rate is reported again when it has moved by this share of the
    /// rate last reported: the first seconds of a connection read high while the buffers between
    /// the host and the link fill (0.7–1 MB on the harness's loopback path, up to the kernel's
    /// autotuned send buffer on a real one), and the suggestion follows the rate as it settles.
    static let carriedMove = 0.25

    /// At least 3 frames withheld, and at least a tenth of the second's frames: a single drop at
    /// home (one frame, then the keyframe asked for at once) never counts, nor a still window (no
    /// frames).
    static func isShort(_ s: Second) -> Bool {
        s.withheld >= 3 && 10 * s.withheld >= s.sent + s.withheld
    }

    private(set) var state = State.fine
    /// The last `window` seconds, oldest first.
    private var recent: [Second] = []
    /// Seconds in a row that were not short.
    private var cleanRun = 0
    /// Seconds in a row with bytes waiting, none taken and nothing heard.
    private var stallRun = 0
    /// The carried rate this spell (from leaving fine until back) last reported; nil for none yet.
    private var reportedCarried: Int?

    /// Closes a second. A verdict when the state changes, and again during a spell when the carried
    /// rate is first measured or has moved by `carriedMove` since it was last reported (never every
    /// second: the device's own stats carry its fps).
    mutating func close(_ s: Second) -> Verdict? {
        recent.append(s)
        if recent.count > Self.window { recent.removeFirst(recent.count - Self.window) }
        let short = Self.isShort(s)
        cleanRun = short ? 0 : cleanRun + 1
        let dead = s.taken == 0 && s.waiting > 0 && !s.heard
        stallRun = dead ? stallRun + 1 : 0
        let shorts = recent.filter(Self.isShort).count
        let before = state
        switch state {
        case .fine:
            if stallRun >= Self.stallSeconds { state = .stalled }
            else if shorts >= Self.shortToBehind { state = .behind }
        case .behind:
            if stallRun >= Self.stallSeconds { state = .stalled }
            else if cleanRun >= Self.cleanToFine { state = .fine }
        case .stalled:
            // Ends at the first second anything is taken or heard: behind while the window says so.
            if !dead { state = shorts >= Self.shortToBehind ? .behind : .fine }
        }
        let carried = carriedKbps
        let verdict = Verdict(state: state, withheld: s.withheld, offered: s.sent + s.withheld, carriedKbps: carried,
                              waiting: s.waiting, reset: false)
        if state == .fine {
            reportedCarried = nil
            return state != before ? verdict : nil
        }
        if state != before {
            reportedCarried = carried
            return verdict
        }
        if let now = carried, reportedCarried.map({ Double(abs(now - $0)) >= Self.carriedMove * Double($0) }) ?? true {
            reportedCarried = now
            return verdict
        }
        return nil
    }

    /// The stream restarted at another quality, or stopped (`judgedAfresh`): the window is cleared
    /// and the state goes back to fine, to be judged afresh. A verdict, marked `reset`, when it was
    /// not fine: picking a lower quality clears the callout at once.
    mutating func reset() -> Verdict? {
        let was = state
        state = .fine
        recent = []
        cleanRun = 0
        stallRun = 0
        reportedCarried = nil
        return was == .fine ? nil : Verdict(state: .fine, withheld: 0, offered: 0, carriedKbps: nil, waiting: 0, reset: true)
    }

    /// What the links are judged at: the stream's bitrate (per 60 fps, as the reports name it), its
    /// frame rate and its capture scale.
    struct Quality: Equatable {
        var bitrate: Int
        var fps: Int
        var captureScale: Double
    }

    /// Whether a restarted stream's links are judged afresh (`reset`): when it runs at another
    /// quality (a bitrate, a rate or a resolution the reports and suggestions were not made for),
    /// and when nothing streams any more (`new` nil). A restart that keeps the quality (a window
    /// picked, a rotation, a resize, the Aa scale, the virtual display) keeps the judgement: the link
    /// and what it must carry are the same. Judged afresh there, a link that could not carry the
    /// quality was reported again 2.5–3 s later, after the device's line had gone (its linger is 2 s):
    /// the line came back, VoiceOver said it again and the Mac logged it again, at every such restart
    /// (the review of 2026-09-27; the pacing harness's linkrestart).
    static func judgedAfresh(from old: Quality?, to new: Quality?) -> Bool {
        new != old
    }

    /// What the link carried in the seconds it set the pace: the bytes taken in the last `window`
    /// seconds that ended with at least `measureWaiting` waiting, over their number, as kilobits a
    /// second; nil until `measureNeeded` such seconds. A mean, not a median: messages are taken
    /// whole, so a keyframe that crosses in 2 s counts as a second of nothing and a second of all
    /// of it.
    var carriedKbps: Int? {
        let measured = recent.filter { $0.waiting >= Self.measureWaiting }
        guard measured.count >= Self.measureNeeded else { return nil }
        let mean = Double(measured.reduce(0) { $0 + $1.taken }) / Double(measured.count)
        return Int((mean * 8 / 1000).rounded())
    }

    /// What would fit (§6.2), relative to the running quality (`bitrate` per 60 fps at
    /// `captureScale`) and the stream's frame rate: the highest preset below the running bitrate
    /// whose rate at `fps` is at most 70 % of what the link carried, Low when none fits, one step
    /// down without a measure; with Standard when that is Low and the stream runs at Retina. With no
    /// preset below the running bitrate (Low, or a hand-set rate under it), the same bitrate at
    /// Standard from Retina, and nothing (nil) from Standard. Never a higher bitrate. A nil capture
    /// scale keeps the resolution.
    static func suggestion(carriedKbps: Int?, bitrate: Int, fps: Int, captureScale: Double) -> (bitrate: Int, captureScale: Double?)? {
        let retina = captureScale >= 1.5
        let lower = QualityPreset.allCases.map(\.rawValue).filter { $0 < bitrate }.sorted()
        guard let oneDown = lower.last else { return retina ? (bitrate, 1) : nil }
        var pick = oneDown
        if let carried = carriedKbps {
            let budget = Double(carried) * 1000 * headroom
            pick = lower.last { Double($0) * Double(max(fps, 1)) / 60 <= budget } ?? lower[0]
        }
        return (pick, pick == QualityPreset.low.rawValue && retina ? 1 : nil)
    }

    // MARK: The host's lines (docs/remote-bundle-plan.md §6.8)

    /// "Link to iPad (iPad14,1): cannot carry Pro (withheld 52 of 58 frames in the last second; the
    /// link carried about 6.4 Mbps); suggesting Low · Standard." The suggestion's resolution is named
    /// when it changes it.
    static func behindLine(device: String, bitrate: Int, withheld: Int, offered: Int, carriedKbps: Int?,
                           suggestion: (bitrate: Int, captureScale: Double?)?) -> String {
        let carried = carriedKbps.map { "; the link carried about \(mbps(kbps: $0)) Mbps" } ?? ""
        let suggesting = suggestion.map { "suggesting \(title($0))" } ?? "nothing lower to suggest"
        return "Link to \(device): cannot carry \(QualityPreset.name(forBitrate: bitrate)) "
            + "(withheld \(withheld) of \(offered) frames in the last second\(carried)); \(suggesting)."
    }

    /// "Link to iPad (iPad14,1): nothing has got through for 3 s, and nothing has come from it (1.2
    /// MB waiting)."
    static func stalledLine(device: String, waiting: Int) -> String {
        "Link to \(device): nothing has got through for \(stallSeconds) s, and nothing has come from it (\(bytes(waiting)) waiting)."
    }

    /// "Link to iPad (iPad14,1): keeping up again." A judged recovery only, never a restart's reset.
    static func fineLine(device: String) -> String { "Link to \(device): keeping up again." }

    /// A suggestion as the lines and the device name it: "Low · Standard" when it names a
    /// resolution, else the preset's name alone ("Ultra").
    static func title(_ s: (bitrate: Int, captureScale: Double?)) -> String {
        s.captureScale.map { QualityPreset.shortTitle(bitrate: s.bitrate, captureScale: $0) } ?? QualityPreset.name(forBitrate: s.bitrate)
    }

    /// 6400 → "6.4", 12000 → "12", 800 → "0.8".
    static func mbps(kbps: Int) -> String {
        let tenths = Int((Double(kbps) / 100).rounded())
        return tenths % 10 == 0 ? "\(tenths / 10)" : "\(tenths / 10).\(tenths % 10)"
    }

    /// 1_200_000 → "1.2 MB", 640_000 → "640 kB".
    static func bytes(_ n: Int) -> String {
        if n >= 1_000_000 {
            let tenths = Int((Double(n) / 100_000).rounded())
            return tenths % 10 == 0 ? "\(tenths / 10) MB" : "\(tenths / 10).\(tenths % 10) MB"
        }
        return "\(Int((Double(n) / 1000).rounded())) kB"
    }
}

/// Compact is an automatic away rung for single-window AppShare sessions. At startup it uses
/// 15 fps with a 250 kbit/s video target, leaving room for control traffic on a 300 kbit/s link.
enum CompactQuality {
    static let fps = 15
    static let bitrate = 250_000

    enum Path: Equatable {
        case probing
        case standard
        case relayed
    }

    struct Probe {
        private(set) var path = Path.probing
        private var highSince: TimeInterval?
        private var lastSample: TimeInterval?
        private var lowSamples = 0

        mutating func observe(rttMs: Int, now: TimeInterval) {
            guard path == .probing, (1...60_000).contains(rttMs),
                  lastSample.map({ now - $0 >= 0.5 }) ?? true else { return }
            lastSample = now
            guard rttMs > 150 else {
                highSince = nil
                lowSamples += 1
                if lowSamples == 2 { path = .standard }
                return
            }
            lowSamples = 0
            if let highSince {
                if now - highSince >= 1.5 { path = .relayed }
            } else {
                highSince = now
            }
        }
    }

    static func lowerBitrate(current: Int, ceiling: Int, carriedKbps: Int?, supported: Bool) -> Int {
        let floor = supported ? bitrate : 1_200_000
        // Leave room for pings, control traffic, and acknowledgements on cellular.
        let proposed = carriedKbps.flatMap { $0 > 0 ? Int(Double($0) * 720) : nil } ?? current / 2
        return min(current, max(floor, min(ceiling, proposed)))
    }
}

/// The same ladder feeds the scoped encoder and the fake harness encoder.
/// The last rung is the viewer's saved maximum. Increases probe one rung at a time.
///
/// On a path whose RTT floor is 360–575 ms an increase is a trial (past `longestTrialFloor`, there is
/// none): a pulse with the current capture for `pulseDuration`, then the stable bitrate again while the
/// pulse's frames are acknowledged.
/// - The pulse is the next rung plus `pulseHeadroom`, above the ceiling too, but never more than the
///   link is known to carry plus `excessBudget` of queue: the known rate is the most of the stable
///   rung, `estimateShare` of the slower of the last two keyframes' delivery rates, and a recent trial's measure (`proven`). A pulse
///   whose frames offer more than that budget ends early. A failed trial leaves at most about a quarter
///   second of queue on any link at least the known rate.
/// - The verdict reads the pulse's own frames: the least delay among its last frames above the same
///   measure before it gives the rate the link carried (the offered rate over the queue's growth).
///   Jitter moves that one delay by about as much as the delays before the pulse spread above their
///   baseline (see `delayWindow`), so a promotion reads the growth with that spread added: the least
///   the link can have carried. Accepted when the least reaches `acceptMargin` × the next rung;
///   inconclusive when only the rate read without the spread does, and then repeated at once, though
///   not twice in a row; congested when the link carried
///   less than `keptUp` of the offer, the frames were not acknowledged in time, or the flight limit
///   held a pulse frame back: the next wait doubles, up to `longestWait`; raised when the link carried
///   all of a bounded pulse and more than was known: the next trial follows at once; inconclusive otherwise,
///   or when the pulse measured too little, a lock or a background pause interrupted it, a keyframe cut
///   it short or the wall clock stepped back: the stable rung, without doubling.
/// Every verdict clears the congestion count and opens a drain cooldown in which ordinary pressure
/// cannot step the stable rung down, and the stale-video rule allows the trial's own queue
/// (`trialDrainAllowance`); a collapse still steps down at once, during a trial too. Frame delays use
/// the server's wall clock, like the frames' encode stamps; the trial's timers and the cooldown use
/// `uptime`, the monotonic clock.
struct AwayVideoQuality {
    static let pulseDuration: TimeInterval = 0.45
    /// The longest RTT floor a trial runs at. `ViewerCredit.budget` caps its feedback delay at 0.6 s, so
    /// past a 575 ms floor the window holds under twice the floor's flight; a committed rung's frames and
    /// keyframe then wait at the window and are dropped for a fresh picture (2 Mbit/s at 700 ms, seen in
    /// the harness). There the ladder keeps the base rule: no increase.
    static let longestTrialFloor: TimeInterval = 0.575
    /// The pulse's rate above the next rung. An encoder's frames between keyframes offer less than its
    /// average (the keyframe's share; in the harness about 0.9 of the pulse at Compact), which still
    /// leaves the offer above `acceptMargin`.
    static let pulseHeadroom = 0.4
    /// The queue a failed pulse may leave on a link at the known rate, in seconds of that rate: the pulse
    /// is at most the known rate plus this over `pulseDuration`, and ends early once its offer would pass it.
    static let excessBudget: TimeInterval = 0.25
    /// The rate the link must have carried to promote: this × the next rung.
    static let acceptMargin = 1.05
    /// A link that carried less than this share of the pulse's offer is congested.
    static let keptUp = 0.9
    /// A bounded pulse must prove this much more than was known to raise the known rate.
    static let raiseMargin = 1.1
    /// The keyframe estimate is taken at this share: a burst's delivery can read high under jitter.
    static let estimateShare = 0.8
    /// The shortest transit a keyframe is taken to have: under it, jitter decides the figure, and the
    /// rate it would give is no longer one any pulse would reach.
    static let shortestTransit: TimeInterval = 0.03
    static let estimateLife: TimeInterval = 12
    static let provenLife: TimeInterval = 20
    /// The pulse's growth: the least frame delay over its last 150 ms of encode stamps.
    static let growthWindow: TimeInterval = 0.15
    /// The baseline: the least frame delay in each quarter second ignores jitter and frames behind a keyframe.
    /// The spread is the median delay's height above it: about half the jitter (±30 ms each way gives
    /// 30 ms), none on a steady link. A promotion reads the growth with it added.
    static let delayWindow: TimeInterval = 0.25
    static let abortGrowth: TimeInterval = 0.12
    static let verdictSlack: TimeInterval = 0.5
    static let drainCooldown: TimeInterval = 2.5
    /// A pulse that measured less than this has no evidence either way.
    static let minimumEvidence: TimeInterval = 0.2
    static let delayHistory: TimeInterval = 2.5
    /// A downstep doubles the wait up to a minute; a congested trial doubles it up to four.
    static let downstepWait = 60
    static let longestWait = 240
    /// HEVCEncoder's periodic keyframe, in seconds: its MaxKeyFrameInterval is
    /// `keyframeIntervalFrames(fps:)`. A pulse starts only while the next one is due 0.7 s or more ahead:
    /// after the pulse and most of a failed pulse's queue, which a keyframe behind it would add to the
    /// trial's oldest frame.
    static let keyframeInterval: TimeInterval = 4
    static let keyframeRoom: TimeInterval = keyframeInterval - 0.7

    static func keyframeIntervalFrames(fps: Int) -> Int { fps * Int(keyframeInterval) }

    /// Whether a keyframe keeps a pulse from starting: one still unacknowledged, or the next periodic one
    /// too close. The interval counts frames, so content that repaints less often has no cadence to wait for
    /// once a keyframe is overdue.
    static func keyframeBlocksProbe(inFlight: Bool, sinceKeyframe: TimeInterval?) -> Bool {
        inFlight || (sinceKeyframe.map { $0 > keyframeRoom && $0 < keyframeInterval + 0.5 } ?? false)
    }

    struct Target: Equatable {
        let bitrate: Int
        let fps: Int
        let scale: Double
    }

    enum ProbeResult: Equatable { case accepted, congested, raised, inconclusive }

    /// What a trial event asks of the encoder (`target`, nil when it stays) and its verdict, if any.
    struct ProbeStep: Equatable {
        var target: Target?
        var result: ProbeResult?
    }

    let ceiling: Target
    private(set) var target: Target
    private var clean = 0
    private var congested = 0
    private var previousCarried = 0
    private(set) var upwardWait = 8
    /// The RTT floor of a long path whose clean wait is over: a trial starts once no keyframe is in flight.
    private var armedFloor: TimeInterval?
    private var cooldownUntil = -TimeInterval.infinity
    /// The last verdict was left open by jitter and its trial repeated at once: the next open one waits.
    private var reopened = false
    /// Acknowledged video frames of the last `delayHistory` seconds: encode stamp and acknowledgement.
    private var delays: [(at: TimeInterval, acked: TimeInterval)] = []
    /// The last keyframes' delivery rates (bit/s) and when they were measured (uptime).
    private var keyframeRates: [(rate: Int, at: TimeInterval)] = []
    /// The rate the last conclusive trial measured, and when (uptime).
    private(set) var proven: (rate: Int, at: TimeInterval)?
    private struct UpwardProbe {
        let stable: Target
        let next: Target
        let pulse: Target
        /// The rate the pulse's excess is bounded against.
        let known: Int
        let started: TimeInterval
        let startedUp: TimeInterval
        let floor: TimeInterval
        let baseline: TimeInterval
        /// The delays' spread above the baseline before the pulse (see `delayWindow`).
        let spread: TimeInterval
        let sentAtStart: UInt64
        var pulseEnd: TimeInterval?
        var through: UInt64?
        var offered = 0
        var firstFrame: TimeInterval?
        var lastFrame: TimeInterval?
        var keyframe = false
        var acked: [(at: TimeInterval, delay: TimeInterval)] = []
    }
    private var probe: UpwardProbe?
    var probingUpward: Bool { probe != nil }
    var armed: Bool { probe == nil && armedFloor != nil }
    /// In-flight bytes while the pulse runs: the pulse rate over the RTT floor plus 150 ms for a
    /// frame, ACK batching and jitter. A failed pulse cannot open a window of seconds.
    var probeFlightLimit: Int? {
        guard let trial = probe, trial.pulseEnd == nil else { return nil }
        return max(64 * 1024, Int(Double(trial.pulse.bitrate) / 8 * (trial.floor + 0.15)))
    }
    /// The credit window's bitrate: the pulse's until its frames are acknowledged, so that the stable
    /// frames after it do not wait behind the pulse's own flight.
    var windowBitrate: Int { probe?.pulse.bitrate ?? target.bitrate }
    /// The rung the link holds without the trial: what anything but the stream is sent within.
    var stableBitrate: Int { probe?.stable.bitrate ?? target.bitrate }
    /// When the trial needs a look without an event (uptime): the pulse's end, then the verdict's deadline.
    var probeDeadline: TimeInterval? {
        guard let trial = probe else { return nil }
        if let end = trial.pulseEnd { return end + trial.floor + Self.verdictSlack }
        return trial.startedUp + Self.pulseDuration
    }
    /// The extra age the stale-video rule allows while a trial or its drain runs: its bounded queue.
    func trialDrainAllowance(uptime: TimeInterval) -> TimeInterval {
        probe != nil || uptime < cooldownUntil ? Self.excessBudget : 0
    }

    private var rungs: [Target] {
        [
            Target(bitrate: CompactQuality.bitrate, fps: CompactQuality.fps, scale: 1),
            Target(bitrate: 650_000, fps: 24, scale: 1),
            Target(bitrate: 1_250_000, fps: 30, scale: 1),
            Target(bitrate: 2_500_000, fps: 30, scale: 1),
            Target(bitrate: 5_000_000, fps: 60, scale: 1),
            Target(bitrate: 9_000_000, fps: 60, scale: 1.5),
        ].filter { $0.bitrate < ceiling.bitrate }.map {
            Target(bitrate: $0.bitrate, fps: min($0.fps, ceiling.fps), scale: min($0.scale, ceiling.scale))
        } + [ceiling]
    }

    init(ceiling: Target, compact: Bool) {
        self.ceiling = ceiling
        target = ceiling
        if compact { target = rungs[0] }
    }

    mutating func sample(offered: Int, withheld: Int, carried: Int, queuedFor: TimeInterval, rtt: TimeInterval,
                         staleDelivery: Bool = false, rttFloor: TimeInterval = 0, now: TimeInterval = 0,
                         uptime: TimeInterval? = nil, keyframeInFlight: Bool = false, sent: UInt64 = 0) -> Target? {
        let up = uptime ?? now
        let crowded = withheld >= 3 && withheld * 5 >= offered
        let late = queuedFor > max(0.45, rtt * 2.5) && withheld > 0
        if let trial = probe {
            // A collapse does not wait for the trial's verdict: the pulse rolls back with the step down.
            guard offered > 0, crowded || late, staleDelivery, withheld * 2 >= offered,
                  carried < trial.stable.bitrate / 3 else { return nil }
            _ = finish(.congested, uptime: up)
        }
        guard offered > 0 else { clean = 0; congested = 0; armedFloor = nil; return nil }
        if crowded || late {
            clean = 0
            armedFloor = nil
            defer { previousCarried = carried }
            // A full second of age and severe pressure despite advancing ACKs is
            // enough evidence of a live collapse. Ordinary pressure needs two samples,
            // and none while a trial's leftover queue drains.
            let collapse = staleDelivery && withheld * 2 >= offered && carried < target.bitrate / 3
            guard up >= cooldownUntil || collapse else { congested = 0; return nil }
            congested += 1
            guard congested >= 2 || collapse, target != rungs[0] else { return nil }
            let lower = rungs.filter { $0.bitrate < target.bitrate }
            let capacity = congested >= 2 ? Int(Double(carried + previousCarried) * 0.375) : carried * 3 / 4
            let next = lower.last { $0.bitrate <= capacity } ?? lower[0]
            congested = 0
            upwardWait = max(upwardWait, min(Self.downstepWait, upwardWait * 2))
            proven = nil
            target = next
            return next
        }
        congested = 0
        // A high RTT can include queueing. Do not use it to widen the age limit for a quality increase.
        let needsProbe = rttFloor >= 0.36
        let cleanAge = needsProbe ? rttFloor + 0.10 : 0.36
        guard withheld == 0, queuedFor < cleanAge else { clean = 0; armedFloor = nil; return nil }
        clean += 1
        guard clean >= upwardWait, let next = rungs.first(where: { $0.bitrate > target.bitrate }) else { return nil }
        if needsProbe {
            // Past `longestTrialFloor` the base rule holds: no increase. The clean seconds still count, so
            // a floor that settles below it (the first acknowledgements under jitter) is not held back.
            guard rttFloor <= Self.longestTrialFloor else { return nil }
            armedFloor = rttFloor
            return startProbe(now: now, uptime: up, sent: sent, keyframeInFlight: keyframeInFlight)
        }
        clean = 0
        target = next
        return next
    }

    /// The rate the link is known to carry: the stable rung, the last keyframes' delivery at
    /// `estimateShare`, a recent trial's measure.
    func knownRate(uptime: TimeInterval) -> Int {
        let estimate = keyframeRates.filter { uptime - $0.at <= Self.estimateLife }.map(\.rate).min()
            .map { Int(Double($0) * Self.estimateShare) } ?? 0
        let measured = proven.flatMap { uptime - $0.at <= Self.provenLife ? $0.rate : nil } ?? 0
        return max(target.bitrate, estimate, measured)
    }

    /// Starts an armed trial (the sweep's sample, or an acknowledgement after a keyframe): never with a
    /// keyframe in flight, whose burst would hide the link's answer, nor before the frame delays before
    /// it are known. Returns the pulse's target.
    mutating func startProbe(now: TimeInterval, uptime: TimeInterval? = nil, sent: UInt64,
                             keyframeInFlight: Bool) -> Target? {
        let up = uptime ?? now
        guard probe == nil, let floor = armedFloor, !keyframeInFlight,
              let next = rungs.first(where: { $0.bitrate > target.bitrate }),
              let baseline = delayBaseline(now: now) else { return nil }
        armedFloor = nil
        clean = 0
        let known = knownRate(uptime: up)
        let full = Double(next.bitrate) * (1 + Self.pulseHeadroom)
        let bounded = Double(known) * (1 + Self.excessBudget / Self.pulseDuration)
        // Only a successful trial may change cadence or resolution and restart capture.
        let pulse = Target(bitrate: Int(min(full, bounded)), fps: target.fps, scale: target.scale)
        probe = UpwardProbe(stable: target, next: next, pulse: pulse, known: known, started: now, startedUp: up,
                            floor: floor, baseline: baseline.least, spread: baseline.spread, sentAtStart: sent)
        target = pulse
        return pulse
    }

    /// A keyframe's delivery: its size and the time from handing it over to its acknowledgement, less the
    /// RTT floor. Bytes queued ahead of it only make the rate read lower.
    mutating func observeKeyframe(bits: Int, transit: TimeInterval, uptime: TimeInterval) {
        guard bits > 0, transit.isFinite else { return }
        keyframeRates.append((Int(Double(bits) / max(transit, Self.shortestTransit)), uptime))
        if keyframeRates.count > 2 { keyframeRates.removeFirst(keyframeRates.count - 2) }
    }

    /// Video frames just acknowledged (`ViewerCredit.justAcked`): encode stamps and end offsets.
    mutating func observeAcked(_ frames: [(at: TimeInterval, end: UInt64)], now: TimeInterval) {
        for frame in frames where now >= frame.at {
            delays.append((frame.at, now))
            if let trial = probe, frame.end > trial.sentAtStart, trial.through.map({ frame.end <= $0 }) ?? true {
                probe?.acked.append((frame.at, now - frame.at))
            }
        }
        if let keep = delays.firstIndex(where: { $0.acked >= now - Self.delayHistory }) {
            delays.removeFirst(keep)
        } else {
            delays.removeAll(keepingCapacity: true)
        }
    }

    /// A video frame the encoder offered while the pulse runs, before the server queues it. A keyframe
    /// ends the pulse first, so that it never queues behind the pulse's extra bytes; so does an offer
    /// past the excess budget.
    mutating func recordProbeFrame(bytes: Int, keyframe: Bool, at: TimeInterval, now: TimeInterval,
                                   uptime: TimeInterval? = nil, sent: UInt64) -> ProbeStep? {
        let up = uptime ?? now
        guard var trial = probe, trial.pulseEnd == nil else { return nil }
        if keyframe {
            probe?.keyframe = true
            return endPulse(uptime: up, sent: sent)
        }
        guard at >= trial.started else { return nil }
        trial.offered += bytes
        if trial.firstFrame == nil { trial.firstFrame = at }
        trial.lastFrame = at
        probe = trial
        let excess = Double(trial.offered) * 8 - Double(trial.known) * max(0, up - trial.startedUp)
        // Ended while one more frame like this one still fits the budget.
        if excess + Double(bytes) * 8 > Double(trial.known) * Self.excessBudget { return endPulse(uptime: up, sent: sent) }
        return nil
    }

    /// The trial at an event: the sweep, a frame, an acknowledgement, its deadline, or the flight
    /// limit holding a pulse frame back (`creditBlocked`).
    mutating func observeProbe(now: TimeInterval, uptime: TimeInterval? = nil, sent: UInt64, acknowledged: UInt64,
                               interrupted: Bool, creditBlocked: Bool = false) -> ProbeStep? {
        let up = uptime ?? now
        guard let trial = probe else { return nil }
        // A lock, a background pause or a revoked session says nothing about the link, nor do delays
        // read across a wall clock stepped back.
        if interrupted || now < trial.started { return finish(.inconclusive, uptime: up) }
        if creditBlocked, trial.pulseEnd == nil { return finish(.congested, uptime: up) }
        if let growth = Self.growth(trial), growth.delay > Self.abortGrowth { return finish(.congested, uptime: up) }
        guard let end = trial.pulseEnd, let through = trial.through else {
            guard up - trial.startedUp >= Self.pulseDuration else { return nil }
            return endPulse(uptime: up, sent: sent)
        }
        if acknowledged < through {
            guard up - end >= trial.floor + Self.verdictSlack else { return nil }
            return finish(.congested, uptime: up)
        }
        guard let first = trial.firstFrame, let last = trial.lastFrame else {
            return finish(.inconclusive, uptime: up)
        }
        let interval = 1 / Double(max(1, trial.stable.fps))
        let measured = last - first + interval
        guard measured >= Self.minimumEvidence, let growth = Self.growth(trial) else {
            return finish(.inconclusive, uptime: up)
        }
        // The queue grows by (offer ÷ link − 1) per second of offer: the rate the link carried. Jitter
        // moves the one delay read by about the spread before the pulse: a promotion needs the least
        // the link can have carried with that spread added to the growth.
        let offer = Double(trial.offered) * 8 / measured
        let before = max(interval, growth.at - first + interval)
        let carried = offer * before / (before + max(0, growth.delay))
        let least = offer * before / (before + max(0, growth.delay) + trial.spread)
        let result: ProbeResult
        if least >= Self.acceptMargin * Double(trial.next.bitrate) {
            result = .accepted
        } else if carried >= Self.acceptMargin * Double(trial.next.bitrate) {
            // Only the reading without the spread passes the next rung: neither a promotion nor a
            // failure. The trial is repeated at once, but not twice in a row.
            proven = (Int(carried), up)
            let again = !reopened
            let step = finish(.inconclusive, uptime: up)
            if again {
                armedFloor = trial.floor
                clean = upwardWait
                reopened = true
            }
            return step
        } else if carried < Self.keptUp * offer {
            result = .congested
        } else if carried >= Self.raiseMargin * Double(trial.known) {
            result = .raised
        } else {
            // The link kept up with an offer too small to say more (VBR on still content).
            result = .inconclusive
        }
        proven = (Int(carried), up)
        return finish(result, uptime: up)
    }

    private mutating func endPulse(uptime: TimeInterval, sent: UInt64) -> ProbeStep {
        guard let trial = probe else { return ProbeStep() }
        probe?.pulseEnd = uptime
        probe?.through = sent
        target = trial.stable
        if sent <= trial.sentAtStart { return finish(.inconclusive, uptime: uptime, from: trial.pulse) }
        return ProbeStep(target: trial.stable, result: nil)
    }

    private mutating func finish(_ result: ProbeResult, uptime: TimeInterval, from previous: Target? = nil) -> ProbeStep {
        guard let trial = probe else { return ProbeStep() }
        let before = previous ?? target
        probe = nil
        congested = 0
        previousCarried = 0
        clean = 0
        reopened = false
        cooldownUntil = uptime + Self.drainCooldown
        switch result {
        case .accepted:
            target = trial.next
        case .congested:
            target = trial.stable
            upwardWait = min(Self.longestWait, upwardWait * 2)
        case .raised:
            // The link carried a bounded pulse in full: the next, larger one follows at once.
            target = trial.stable
            armedFloor = trial.floor
            clean = upwardWait
        case .inconclusive:
            target = trial.stable
            // A keyframe that cut the pulse short: try again once it has been delivered.
            if trial.keyframe {
                armedFloor = trial.floor
                clean = upwardWait
            }
        }
        return ProbeStep(target: target != before ? target : nil, result: result)
    }

    /// The least delay among the pulse's latest acknowledged frames (a `growthWindow` of encode stamps)
    /// above the baseline, and that frame's encode stamp; nil with fewer than two such frames.
    private static func growth(_ trial: UpwardProbe) -> (delay: TimeInterval, at: TimeInterval)? {
        guard let last = trial.acked.last?.at else { return nil }
        let window = trial.acked.filter { $0.at >= last - growthWindow }
        guard window.count >= 2, let least = window.min(by: { $0.delay < $1.delay }) else { return nil }
        return (least.delay - trial.baseline, least.at)
    }

    /// Over the last two seconds: the median of the least frame delay acknowledged in each `delayWindow`,
    /// and the median delay's height above it, the spread.
    private func delayBaseline(now: TimeInterval) -> (least: TimeInterval, spread: TimeInterval)? {
        var least: [Int: TimeInterval] = [:]
        var all: [TimeInterval] = []
        for d in delays where d.acked <= now && d.acked >= now - 2 {
            let bin = Int((now - d.acked) / Self.delayWindow)
            least[bin] = min(least[bin] ?? .infinity, d.acked - d.at)
            all.append(d.acked - d.at)
        }
        guard least.count >= 2 else { return nil }
        let sorted = least.values.sorted()
        let baseline = sorted[(sorted.count - 1) / 2]
        all.sort()
        return (baseline, max(0, all[(all.count - 1) / 2] - baseline))
    }
}

