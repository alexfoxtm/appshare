import Foundation

/// The per-viewer frame and recovery decisions, independent of Network.framework.
enum FramePacing {
    static let ceiling = 64 << 20
    static let idleBytes = 16 << 10
    private static let awayBudget = 256 << 10
    private static let awaySlack = 128 << 10
    private static let awayKeyframeHold = 512 << 10

    struct State {
        var needsKeyframe = true
        var awaitingFirst = true
        var wantsKeyframe = false
        var lastLoss: TimeInterval?
        var backlogFloor = 0

        mutating func restart() {
            needsKeyframe = true
            awaitingFirst = true
            wantsKeyframe = false
        }

        var recovering: Bool { needsKeyframe && !awaitingFirst }
    }

    struct Backlog {
        var bytes = 0
        var messages = 0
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
            let fits = away ? backlog.bytes <= awayBudget : !late
            if keyframe, hasFormat, state.awaitingFirst || fits {
                state.awaitingFirst = false
                state.needsKeyframe = false
                state.wantsKeyframe = false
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
        state.wantsKeyframe = !oneOff
        if !away { state.lastLoss = now }
        return .drop(askNow: oneOff)
    }

    static func calm(_ state: State, now: TimeInterval) -> Bool {
        state.lastLoss.map { now - $0 >= 2 } ?? true
    }

    static func readyToAsk(_ state: State, backlog: Backlog) -> Bool {
        state.recovering && state.wantsKeyframe && backlog.bytes <= idleBytes && backlog.oldestWait < 1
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
    static let reserve = 4096

    let openedAt: TimeInterval
    let away: Bool
    var sent: UInt64 = 0
    private(set) var acknowledged: UInt64 = 0
    private(set) var rtt: TimeInterval = 0.15
    private(set) var confirmed = false
    private var offeredRTT: TimeInterval = 0.15
    var acknowledgedThisSecond = 0
    var measuredBitrate: Int?
    private var congestedSeconds = 0
    private var priorCarried = 0
    private(set) var minimumRTT = Double.infinity
    var video = FramePacing.FrameTimes()
    var videoEnds: [UInt64] = []

    init(now: TimeInterval, away: Bool) {
        self.away = away
        openedAt = now
    }

    var pending: Int { Int(sent - acknowledged) }

    func budget(bitrate: Int) -> Int {
        let jitterFloor = away ? min(0.16, offeredRTT * 1.75 + 0.025) : 0.035
        let feedbackDelay = min(max(rtt + 0.025, jitterFloor, 0.035), 0.6)
        let bytes = Double(min(bitrate, measuredBitrate ?? bitrate)) / 8 * feedbackDelay * 2
        return min(1 << 20, max(8192, Int(bytes)))
    }

    func fits(_ bytes: Int, bitrate: Int) -> Bool {
        confirmed && (pending == 0 || pending + bytes <= budget(bitrate: bitrate))
    }

    mutating func handed(_ bytes: Int, frameAt: TimeInterval? = nil) {
        sent += UInt64(bytes)
        if let frameAt {
            video.append(frameAt)
            videoEnds.append(sent)
        }
    }

    mutating func observeRTT(milliseconds: Int) {
        guard confirmed, (1...1000).contains(milliseconds) else { return }
        // Allow for radio jitter and the acknowledgement interval without using
        // a p95 measured behind an already congested send queue as the baseline.
        let sample = Double(milliseconds) / 1000
        minimumRTT = min(minimumRTT, sample)
        let limited = min(sample, offeredRTT * 2 + 0.035)
        rtt = rtt * 0.75 + limited * 0.25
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

    mutating func acknowledge(_ offset: UInt64, now: TimeInterval) -> Bool {
        guard offset >= acknowledged, offset <= sent else { return false }
        if !confirmed {
            rtt = max(0.001, now - openedAt)
            minimumRTT = rtt
            offeredRTT = rtt
            confirmed = true
        } else {
            guard offset > acknowledged else { return false }
        }
        acknowledgedThisSecond += Int(offset - acknowledged)
        acknowledged = offset
        let frames = videoEnds.prefix { $0 <= offset }.count
        for _ in 0..<frames { video.removeOldest() }
        videoEnds.removeFirst(frames)
        return true
    }
}
