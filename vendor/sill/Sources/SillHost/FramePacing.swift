import Foundation

/// The per-viewer frame and recovery decisions, independent of Network.framework.
enum FramePacing {
    static let ceiling = 64 << 20
    static let idleBytes = 16 << 10
    static let defaultIdleCatalogGrace: TimeInterval = 4.5
    private static let awayBudget = 256 << 10
    private static let awaySlack = 128 << 10
    private static let awayKeyframeHold = 512 << 10

    /// A quick round trip alone says little about downlink capacity. Above LAN RTT,
    /// keep at least the original picker grace even on a short-delay path.
    static func idleCatalogGrace(rtt: TimeInterval?) -> TimeInterval {
        guard let rtt, rtt < 0.20 else { return defaultIdleCatalogGrace }
        if rtt <= 0.035 { return 0.35 }
        return max(1.5, 1.3 + (rtt - 0.13) * (3.2 / 0.07))
    }

    struct State {
        var needsKeyframe = true
        var awaitingFirst = true
        var wantsKeyframe = false
        var lastLoss: TimeInterval?
        var backlogFloor = 0
        private(set) var recoveryRequestedAt: TimeInterval?

        mutating func restart() {
            needsKeyframe = true
            awaitingFirst = true
            wantsKeyframe = false
            recoveryRequestedAt = nil
        }

        mutating func admittedKeyframe() {
            needsKeyframe = false
            wantsKeyframe = false
            recoveryRequestedAt = nil
        }

        /// The encoder may drop a request without producing a frame. Keep the intent until a
        /// keyframe is admitted, with a slower retry than the first credit-based request.
        func recoveryRequestDue(uptime: TimeInterval) -> Bool {
            needsKeyframe && wantsKeyframe && (recoveryRequestedAt.map { uptime - $0 >= 2 } ?? true)
        }

        mutating func requestedRecovery(uptime: TimeInterval) {
            recoveryRequestedAt = uptime
        }

        var recovering: Bool { needsKeyframe && !awaitingFirst }
    }

    struct Backlog {
        var bytes = 0
        var messages = 0
        var frames = 0
        var oldestWait: TimeInterval = 0
        var keyframeBytes = 0
    }

    enum Decision: Equatable {
        case send(parameterSets: Bool)
        case wait(counted: Bool)
        case drop(askNow: Bool)
    }

    static func frame(away: Bool, keyframe: Bool, hasFormat: Bool, backlog: Backlog,
                      now: TimeInterval, state: inout State) -> Decision {
        let late = backlog.oldestWait >= 1
        if away { state.backlogFloor = min(state.backlogFloor, backlog.bytes) }
        if state.needsKeyframe {
            // A home recovery must not stack a fresh reference picture behind queued video.
            // A large first keyframe can take several frame intervals on a phone's hotspot.
            let fits = away ? backlog.bytes <= awayBudget
                : !late && backlog.frames == 0 && backlog.bytes <= awayBudget
            if keyframe, hasFormat, state.awaitingFirst || fits {
                state.awaitingFirst = false
                state.admittedKeyframe()
                return .send(parameterSets: true)
            }
            if !state.awaitingFirst {
                if !away { state.lastLoss = now }
                if keyframe { state.wantsKeyframe = true }
            }
            return .wait(counted: !state.awaitingFirst)
        }
        // The away byte budget also allows deltas to follow a large keyframe already in flight.
        let overBudget: Bool
        if away {
            overBudget = backlog.keyframeBytes > 0
                ? backlog.bytes - backlog.keyframeBytes > awayKeyframeHold
                : backlog.bytes > max(awayBudget, state.backlogFloor + awaySlack)
        } else {
            overBudget = late || (!keyframe && backlog.messages > 2)
        }
        guard overBudget else { return .send(parameterSets: false) }
        let oneOff = !away && !late && calm(state, now: now)
        state.needsKeyframe = true
        state.wantsKeyframe = true
        if !away { state.lastLoss = now }
        return .drop(askNow: oneOff)
    }

    static func calm(_ state: State, now: TimeInterval) -> Bool {
        state.lastLoss.map { now - $0 >= 2 } ?? true
    }

    static func readyToAsk(_ state: State, backlog: Backlog) -> Bool {
        state.recovering && state.wantsKeyframe && backlog.bytes <= idleBytes && backlog.oldestWait < 1
    }

    /// Receiver credit can fit an ordinary keyframe behind pending video. Recovery of a lost
    /// home picture waits for that video to drain before using its indivisible-frame allowance.
    static func creditRecoveryFits(away: Bool, recovering: Bool, credit: ViewerCredit) -> Bool {
        away || !recovering || (credit.confirmed && credit.video.oldest == nil && credit.pending <= awayBudget)
    }

    static func requestDue(now: TimeInterval, lastRequest: TimeInterval, lastKeyframe: TimeInterval,
                           besideHealthyHome: Bool) -> Bool {
        if besideHealthyHome { return now - max(lastRequest, lastKeyframe) >= 4 }
        return now - lastRequest >= 2
    }

    enum Eviction: Equatable {
        case backlog
        case drain
    }

    static func eviction(awayOrBackground: Bool, connectedFor: TimeInterval, backlog: Backlog,
                         sinceDrain: TimeInterval?) -> Eviction? {
        if backlog.bytes > ceiling { return .backlog }
        guard connectedFor >= (awayOrBackground ? 15 : 8) else { return nil }
        let limit: TimeInterval = awayOrBackground ? 30 : 10
        if let sinceDrain, sinceDrain >= limit { return .drain }
        return backlog.oldestWait >= limit ? .backlog : nil
    }

    /// Content-processed completions drain the connection's send queue in submission order.
    struct FrameTimes {
        private var times: [TimeInterval] = []
        private var head = 0

        var count: Int { times.count - head }
        var oldest: TimeInterval? { head < times.count ? times[head] : nil }

        mutating func append(_ now: TimeInterval) { times.append(now) }

        mutating func removeOldest() {
            guard oldest != nil else { return }
            head += 1
            if head == times.count {
                times.removeAll(keepingCapacity: true)
                head = 0
            } else if head >= 1024 {
                times.removeFirst(head)
                head = 0
            }
        }
    }
}

/// End-to-end credit follows complete messages through TCP, TLS and any loopback relay.
/// The encoder is allowed one complete access unit when the wire is otherwise empty.
struct ViewerCredit {
    static let staleAfter: TimeInterval = 1
    static let confirmationTimeout: TimeInterval = 3
    private static let baselineWindow: TimeInterval = 20

    let openedAt: TimeInterval
    let away: Bool
    var sent: UInt64 = 0
    private(set) var acknowledged: UInt64 = 0
    private(set) var rtt: TimeInterval = 0.15
    private(set) var confirmed = false
    private var rttSamples: [(second: TimeInterval, rtt: TimeInterval)] = []
    var acknowledgedThisSecond = 0
    var measuredBitrate: Int?
    var congestedSeconds = 0
    private var priorCarried = 0
    private var lastAckAt: TimeInterval?
    private var longestAckGap: TimeInterval = 0
    var wasStalled = false
    var minimumRTT: TimeInterval { rttSamples.map(\.rtt).min() ?? 0.15 }
    private var indivisibleKeyframe: (start: UInt64, end: UInt64, progressAt: TimeInterval)?
    var video = FramePacing.FrameTimes()
    var videoEnds: [UInt64] = []
    /// The video frames the last `acknowledge` completed: encode stamps and end offsets.
    private(set) var justAcked: [(at: TimeInterval, end: UInt64)] = []

    init(now: TimeInterval, away: Bool) {
        self.away = away
        openedAt = now
    }

    var pending: Int { Int(sent - acknowledged) }

    func budget(bitrate: Int) -> Int {
        let jitterFloor = away ? min(0.16, minimumRTT * 1.75 + 0.025) : 0.035
        let feedbackDelay = min(max(rtt + 0.025, jitterFloor, 0.035), 0.6)
        let bytes = Double(min(bitrate, measuredBitrate ?? bitrate)) / 8 * feedbackDelay * 2
        return min(1 << 20, max(8192, Int(bytes)))
    }

    func fits(_ bytes: Int, bitrate: Int, followingKeyframe: Bool = false, reservingAudio: Bool = false) -> Bool {
        guard confirmed else { return false }
        // An indivisible keyframe has its own allowance. Let dependent frames follow it
        // within the ordinary window so they need not wait an extra feedback round trip.
        var outstanding = pending
        if followingKeyframe, let frame = indivisibleKeyframe {
            outstanding -= Int(frame.end - max(frame.start, acknowledged))
        }
        let window = budget(bitrate: bitrate)
        // Leave space for sound during a feedback round trip without shrinking small video windows too far.
        let reserve = reservingAudio ? min(window / 4, 12 << 10) : 0
        return pending == 0 || outstanding + bytes <= window - reserve
    }

    // Keep one large keyframe's serialization separate from dependent-frame credit.
    // On a responsive away path it may follow a short in-flight prefix, within one
    // ordinary window of bytes. Slower paths wait for the prior picture to drain.
    func canSendKeyframe(_ bytes: Int, bitrate: Int, now: TimeInterval) -> Bool {
        guard away, confirmed, indivisibleKeyframe == nil, minimumRTT < 0.20 else { return false }
        let window = budget(bitrate: bitrate)
        return bytes > window / 2 && bytes <= window && pending <= window / 2
            && video.oldest.map { now - $0 <= max(0.15, rtt) } != false
    }

    func advancingKeyframe(now: TimeInterval) -> Bool {
        indivisibleKeyframe.map { now - $0.progressAt <= Self.staleAfter } ?? false
    }

    /// `allowance`: extra age an upward trial's own bounded queue may add (`AwayVideoQuality.trialDrainAllowance`).
    func staleVideo(now: TimeInterval, allowance: TimeInterval = 0) -> Bool {
        guard let oldest = video.oldest, now - oldest > Self.staleAfter + allowance else { return false }
        return !advancingKeyframe(now: now)
    }

    mutating func handed(_ bytes: Int, frameAt: TimeInterval? = nil, indivisibleAt: TimeInterval? = nil) {
        if let indivisibleAt {
            indivisibleKeyframe = (sent, sent + UInt64(bytes), indivisibleAt)
        }
        sent += UInt64(bytes)
        if let frameAt {
            video.append(frameAt)
            videoEnds.append(sent)
        }
    }

    private mutating func recordRTT(_ rtt: TimeInterval, now: TimeInterval) {
        let second = now.rounded(.down)
        rttSamples.removeAll { $0.second <= second - Self.baselineWindow || $0.second > second }
        if let last = rttSamples.indices.last, rttSamples[last].second == second {
            rttSamples[last].rtt = min(rttSamples[last].rtt, rtt)
        } else {
            rttSamples.append((second, rtt))
        }
    }

    mutating func observeRTT(milliseconds: Int, now: TimeInterval) {
        guard confirmed, (1...1000).contains(milliseconds) else { return }
        let sample = Double(milliseconds) / 1000
        recordRTT(sample, now: now)
        // Don't size the send window to a transient queue behind a single pong.
        let limited = min(sample, minimumRTT * 2 + 0.035)
        rtt = rtt * 0.75 + limited * 0.25
    }

    mutating func shouldSample(backgroundPaused: Bool, now: TimeInterval) -> Bool {
        // Count gaps across sweep boundaries, including an open gap while video is owed.
        let openGap = video.oldest.flatMap { _ in lastAckAt.map { now - $0 } } ?? 0
        let stalled = backgroundPaused || max(longestAckGap, openGap) >= 0.5
            || (acknowledgedThisSecond == 0 && (video.oldest != nil || wasStalled))
        // The first advancing interval can include frames withheld during the stall.
        defer {
            wasStalled = stalled
            longestAckGap = 0
        }
        return confirmed && acknowledgedThisSecond > 0 && !stalled && !wasStalled
    }

    mutating func observeThroughput(carried: Int, offered: Int, withheld: Int) {
        if offered > 0, withheld >= 3, withheld * 5 >= offered, carried > 0 {
            congestedSeconds += 1
            if congestedSeconds >= 2 {
                measuredBitrate = max(650_000, carried, priorCarried)
            }
            priorCarried = carried
        } else {
            congestedSeconds = 0
        }
    }

    mutating func resetThroughputEstimate() {
        measuredBitrate = nil
        congestedSeconds = 0
    }

    mutating func acknowledge(_ offset: UInt64, now: TimeInterval) -> Bool {
        guard offset >= acknowledged, offset <= sent else { return false }
        if !confirmed {
            rtt = max(0.001, now - openedAt)
            recordRTT(rtt, now: now)
            confirmed = true
        } else {
            guard offset > acknowledged else { return false }
        }
        if offset > acknowledged {
            if let lastAckAt { longestAckGap = max(longestAckGap, now - lastAckAt) }
            lastAckAt = now
        }
        acknowledgedThisSecond += Int(offset - acknowledged)
        acknowledged = offset
        if let frame = indivisibleKeyframe, offset > frame.start {
            if offset >= frame.end { indivisibleKeyframe = nil }
            else { indivisibleKeyframe?.progressAt = now }
        }
        let frames = videoEnds.prefix { $0 <= offset }.count
        justAcked.removeAll(keepingCapacity: true)
        for end in videoEnds.prefix(frames) {
            if let at = video.oldest { justAcked.append((at, end)) }
            video.removeOldest()
        }
        videoEnds.removeFirst(frames)
        return true
    }
}
