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
