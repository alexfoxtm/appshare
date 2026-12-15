import Foundation

/// The per-viewer frame and recovery decisions, independent of Network.framework.
enum FramePacing {
    static let ceiling = 64 << 20
    static let idleBytes = 16 << 10
    static let defaultIdleCatalogGrace: TimeInterval = 4.5
    private static let awayBudget = 256 << 10
    private static let awaySlack = 128 << 10
    private static let awayKeyframeHold = 512 << 10
    /// A home viewer without credit (the loss that remains of Saffsanity/sill#442). A keyframe too
    /// large for the socket buffer to hide (over `awayBudget`) waits in the connection on any link.
    /// Deltas follow it while it is taken, and afterwards for as long again as it took (at least
    /// `followWake`), while no more than half its size (at most `followSlack`) waits beyond it: on
    /// a link that takes deltas at under half its rate, they have left by then. A smaller keyframe
    /// that waits means the link is behind, and keeps the three-message rule. The wake is a span
    /// of time. It never follows the queue down.
    static let followWake: TimeInterval = 0.25
    static let followSlack = 1 << 20
    /// How long that keyframe may take before the queue behind it reads late.
    static let keyframeLimit: TimeInterval = 2
    /// A one-off loss's request repeats once this soon. Every later repeat keeps its 2 s.
    /// Sill #450 `fa22ee7b`: after the answering keyframe goes out, one more request may use this
    /// delay when a follower is lost behind the path. An unanswered request still waits 2 s.
    static let earlyRepeatDelay: TimeInterval = 0.25
    /// How many of those quick requests a one-off keeps after its first.
    static let quickRepeats = 1
    /// The time cap: a frame that has waited this long after the keyframe ahead of it was taken
    /// is late, and so is every frame behind it (`FrameTimes.lateWait`). Sill's `HomePacing.homeLate`.
    static let homeLate: TimeInterval = 1
    /// The least time between two home keyframe requests, across home viewers: one keyframe
    /// serves every device that waits for one. Sill's `HomePacing.keyframeSpacing`.
    static let keyframeSpacing: TimeInterval = 0.25
    /// How long a request waits while another home viewer is still taking a keyframe.
    /// Sill's `HomePacing.inFlightKeyframeWait`.
    static let inFlightKeyframeWait: TimeInterval = 4
    /// A home viewer that keeps losing frames asks at most this often. Sill's `repeatSpacing`.
    static let repeatSpacing: TimeInterval = 2
    /// Beside a home viewer that keeps up, and since the last keyframe of any kind: the encoder's
    /// own interval. Sill's `calmSpacing`.
    static let calmSpacing: TimeInterval = 4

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
        /// The last keyframe sent joined a running picture, so its deltas may follow it at home.
        /// A stream's first keyframe and a restart's keep the startup rule. Every keyframe sent sets it.
        fileprivate(set) var followable = false
        /// A one-off loss whose answering keyframe has not come yet.
        fileprivate(set) var oneOffLoss = false
        /// That keyframe came before the queue had drained, so the request may repeat once
        /// after `earlyRepeatDelay`. A request the encoder never answered keeps its 2 s.
        fileprivate(set) var repeatsEarly = false
        /// Requests after the one-off's first that may still go at `earlyRepeatDelay`. Kept when
        /// the answering keyframe is admitted, because the next loss may be a follower stuck
        /// behind the path. A further loss before the viewer keeps up does not refill it.
        fileprivate(set) var quickLeft = 0
        /// The answering keyframe went out, so `quickLeft` may shorten the next request.
        fileprivate(set) var quickArmed = false

        mutating func restart() {
            needsKeyframe = true
            awaitingFirst = true
            wantsKeyframe = false
            recoveryRequestedAt = nil
            clearEarlyRecovery()
        }

        mutating func admittedKeyframe() {
            needsKeyframe = false
            wantsKeyframe = false
            recoveryRequestedAt = nil
            let kept = quickLeft
            clearEarlyRecovery()
            quickLeft = kept
            quickArmed = kept > 0
        }

        mutating func clearEarlyRecovery() {
            oneOffLoss = false
            repeatsEarly = false
            quickLeft = 0
            quickArmed = false
        }

        func canRepeatEarly(legacyHome: Bool, backlog: Backlog) -> Bool {
            legacyHome && backlog.frames == 0 && (repeatsEarly || (quickArmed && quickLeft > 0))
        }

        /// The encoder may drop a request without producing a frame. Keep the intent until a
        /// keyframe is admitted, with a slower retry than the first credit-based request.
        func recoveryRequestDue(uptime: TimeInterval, early: Bool = false) -> Bool {
            let delay = early ? FramePacing.earlyRepeatDelay : 2
            return needsKeyframe && wantsKeyframe && (recoveryRequestedAt.map { uptime - $0 >= delay } ?? true)
        }

        mutating func requestedRecovery(uptime: TimeInterval) {
            // The opening request of a one-off keeps `quickLeft`. The next request spends it,
            // including the sweep after the keyframe was admitted (`quickArmed`).
            let opening = recoveryRequestedAt == nil && !quickArmed
            if !opening, quickLeft > 0 {
                quickLeft -= 1
                if quickLeft == 0 { quickArmed = false }
            }
            if recoveryRequestedAt != nil { oneOffLoss = false }
            recoveryRequestedAt = uptime
            repeatsEarly = false
        }

        var recovering: Bool { needsKeyframe && !awaitingFirst }
    }

    struct Backlog {
        var bytes = 0
        var messages = 0
        var frames = 0
        var oldestWait: TimeInterval = 0
        /// Sum of outstanding keyframes for the away byte budget.
        var keyframeBytes = 0
        /// Latest individual keyframe for legacy home pacing.
        var homeKeyframeBytes = 0
        var framesBeforeHomeKeyframe = false
        /// Since the last keyframe in flight was taken, its bytes, and how long the connection
        /// took to take it. Nil before any was.
        var sinceKeyframe: TimeInterval?
        var takenKeyframeBytes = 0
        var keyframeTook: TimeInterval = 0
        var homeFollowerHold = HomeFollowerHold()
        /// How long the oldest frame not taken has waited, counted from when the keyframe ahead
        /// of it was taken if that is later (`FrameTimes.lateWait`): the time cap's clock.
        var lateWait: TimeInterval = 0
    }

    enum Decision: Equatable {
        case send(parameterSets: Bool)
        case wait(counted: Bool)
        case drop(askNow: Bool)
    }

    static func frame(away: Bool, keyframe: Bool, hasFormat: Bool, frameBytes: Int, backlog: Backlog,
                      now: TimeInterval, state: inout State) -> Decision {
        let slack = followSlack(away: away, backlog: backlog, state: state)
        // The keyframe's time allowance only applies to it and its followers.
        let limit = slack == nil || backlog.framesBeforeHomeKeyframe ? 1 : keyframeLimit
        let late = backlog.oldestWait >= limit
        // The time cap (Sill's `HomePacing.homeLate`): once the keyframe ahead was taken, the wait
        // behind it is bounded from then, whatever the follower allowance. While a keyframe is
        // still in flight the allowance above bounds its followers by bytes instead.
        let capped = !away && backlog.homeKeyframeBytes == 0 && backlog.lateWait > homeLate
        if away { state.backlogFloor = min(state.backlogFloor, backlog.bytes) }
        if state.needsKeyframe {
            // A home recovery must not stack a fresh reference picture behind queued video.
            // A large first keyframe can take several frame intervals on a phone's hotspot.
            let fits = away ? backlog.bytes <= awayBudget
                : !late && backlog.frames == 0 && backlog.bytes <= awayBudget
            if keyframe, hasFormat, state.awaitingFirst || fits {
                state.followable = !away && !state.awaitingFirst
                state.awaitingFirst = false
                state.admittedKeyframe()
                return .send(parameterSets: true)
            }
            if !state.awaitingFirst {
                if !away { state.lastLoss = now }
                if keyframe {
                    state.wantsKeyframe = true
                    if state.oneOffLoss {
                        state.oneOffLoss = false
                        state.repeatsEarly = true
                    }
                }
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
            let follows = slack.map { backlog.bytes - backlog.homeKeyframeBytes + frameBytes <= $0 } ?? false
            let held = backlog.homeFollowerHold.admits(deltaBytes: frameBytes, pendingBytes: backlog.bytes)
            overBudget = capped || late || (!keyframe && backlog.messages > 2 && !follows && !held)
        }
        guard overBudget else {
            if keyframe, !away { state.followable = true }
            return .send(parameterSets: false)
        }
        let oneOff = !away && !late && calm(state, now: now)
        // A small keyframe signals ordinary congestion even after its follower wake expires.
        let lastKeyframe = backlog.homeKeyframeBytes > 0 ? backlog.homeKeyframeBytes : backlog.takenKeyframeBytes
        let behindSmall = (1...awayBudget).contains(lastKeyframe)
        state.needsKeyframe = true
        state.wantsKeyframe = true
        state.oneOffLoss = oneOff && !behindSmall
        if state.oneOffLoss {
            state.quickLeft = Self.quickRepeats
            state.quickArmed = false
        }
        if !away { state.lastLoss = now }
        return .drop(askNow: oneOff)
    }

    /// The bytes of a keyframe in flight, or of one whose wake still lasts. Zero without one.
    private static func recentKeyframe(_ backlog: Backlog) -> Int {
        if backlog.homeKeyframeBytes > 0 { return backlog.homeKeyframeBytes }
        let wake = max(followWake, backlog.keyframeTook)
        return backlog.sinceKeyframe.map { $0 < wake } == true ? backlog.takenKeyframeBytes : 0
    }

    /// What may wait beyond a home viewer's keyframe, in flight or within its wake.
    /// Nil when no delta follows one: the three-message rule and the 1 s limit apply.
    private static func followSlack(away: Bool, backlog: Backlog, state: State) -> Int? {
        guard !away, state.followable else { return nil }
        let keyframe = recentKeyframe(backlog)
        return keyframe > awayBudget ? min(followSlack, keyframe / 2) : nil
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

    /// `early`: the viewer's one early repeat (`State.repeatsEarly`). The idea is the note on
    /// Saffsanity/sill#450. Beside a healthy home viewer the 4 s rule stands.
    static func requestDue(now: TimeInterval, lastRequest: TimeInterval, lastKeyframe: TimeInterval,
                           besideHealthyHome: Bool, early: Bool = false) -> Bool {
        if besideHealthyHome { return now - max(lastRequest, lastKeyframe) >= 4 }
        return now - lastRequest >= (early ? earlyRepeatDelay : 2)
    }

    /// Home keyframe requests shared by every home viewer, as Sill's `HomePacing.Requests`: one
    /// keyframe serves every device that waits for one, so requests are spaced and wait (but not
    /// without end) for a keyframe another viewer is still taking. `reset` ends a stream's wait.
    struct Requests {
        private(set) var lastRequestAt: TimeInterval?
        private(set) var lastKeyframeAt: TimeInterval?

        mutating func recordRequest(now: TimeInterval) { lastRequestAt = now }
        mutating func recordKeyframe(now: TimeInterval) { lastKeyframeAt = now }

        /// A stream stopped: nothing in flight from it may hold the next one's request.
        mutating func reset() {
            lastRequestAt = nil
            lastKeyframeAt = nil
        }

        /// Whether a request may be made now on behalf of one home viewer: never within
        /// `keyframeSpacing` of the last, nor while another home viewer is still taking a keyframe
        /// sent less than `inFlightKeyframeWait` ago. Then at once for a `oneOff`; for a viewer that
        /// keeps losing frames `repeatSpacing` after the last request, and `besideCalm` (another
        /// home viewer has lost nothing for `calmAfter`) `calmSpacing` after it and after the last
        /// keyframe.
        func due(now: TimeInterval, otherHomeKeyframeInFlight: Bool = false,
                 besideCalm: Bool = false, oneOff: Bool = false) -> Bool {
            if let last = lastRequestAt, now - last < FramePacing.keyframeSpacing { return false }
            if otherHomeKeyframeInFlight, let keyframe = lastKeyframeAt,
               now - keyframe < FramePacing.inFlightKeyframeWait { return false }
            if oneOff { return true }
            if besideCalm {
                if let last = lastRequestAt, now - last < FramePacing.calmSpacing { return false }
                if let keyframe = lastKeyframeAt, now - keyframe < FramePacing.calmSpacing { return false }
                return true
            }
            if let last = lastRequestAt, now - last < FramePacing.repeatSpacing { return false }
            return true
        }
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

    /// Saffsanity/sill#443's extra legacy-home follower allowance. It follows the
    /// pending byte floor after the last outstanding keyframe is taken.
    struct HomeFollowerHold {
        private var keyframeBytes = 0
        private var floor = 0

        mutating func sentKeyframe(bytes: Int) {
            keyframeBytes += bytes
        }

        mutating func bytesTaken(pendingBytes: Int, keyframeBytes taken: Int = 0) {
            floor = min(floor, max(0, pendingBytes))
            guard taken > 0 else { return }
            keyframeBytes -= taken
            if keyframeBytes == 0 { floor = max(0, pendingBytes) }
        }

        func admits(deltaBytes: Int, pendingBytes: Int) -> Bool {
            if keyframeBytes > 0 {
                return pendingBytes - keyframeBytes + deltaBytes <= 512 << 10
            }
            return floor > 0 && pendingBytes + deltaBytes <= floor + (128 << 10)
        }
    }

    /// A FIFO position for the newest legacy home keyframe, independent of its timestamp.
    /// Content-processed callbacks remove one frame from the front of the queue at a time.
    struct HomeKeyframe {
        private var framesAhead: Int?
        private var sentAt: TimeInterval = 0
        private var bytes = 0
        private(set) var takenAt: TimeInterval?
        private(set) var took: TimeInterval = 0

        var outstandingBytes: Int { framesAhead == nil ? 0 : bytes }
        var hasOlderFrames: Bool { (framesAhead ?? 0) > 0 }
        var takenBytes: Int { takenAt == nil ? 0 : bytes }

        mutating func sent(bytes: Int, framesAhead: Int, at now: TimeInterval) {
            self.bytes = bytes
            self.framesAhead = framesAhead
            sentAt = now
            takenAt = nil
        }

        mutating func frameTaken(at now: TimeInterval) {
            guard let framesAhead else { return }
            if framesAhead > 0 {
                self.framesAhead = framesAhead - 1
            } else {
                self.framesAhead = nil
                takenAt = now
                took = max(0, now - sentAt)
            }
        }
    }

    /// Content-processed completions drain the connection's send queue in submission order.
    struct FrameTimes {
        private struct Frame {
            var at: TimeInterval
            var keyframe: Bool
        }
        private var times: [Frame] = []
        private var head = 0
        /// When the last keyframe it took was taken: the frames behind it count their wait for the
        /// time cap from then (`lateWait`).
        private var keyframeTakenAt = -TimeInterval.infinity

        var count: Int { times.count - head }
        var oldest: TimeInterval? { head < times.count ? times[head].at : nil }

        mutating func append(_ now: TimeInterval, keyframe: Bool = false) {
            times.append(Frame(at: now, keyframe: keyframe))
        }

        /// The oldest was taken at `takenAt` (its `.contentProcessed`).
        mutating func removeOldest(at takenAt: TimeInterval? = nil) {
            guard head < times.count else { return }
            if times[head].keyframe, let takenAt { keyframeTakenAt = takenAt }
            head += 1
            if head == times.count {
                times.removeAll(keepingCapacity: true)
                head = 0
            } else if head >= 1024 {
                times.removeFirst(head)
                head = 0
            }
        }

        /// The oldest frame's wait counted from when the keyframe ahead of it was taken, if that is
        /// later; 0 with none. The time cap's (`FramePacing.homeLate`): the frames that queued
        /// behind a keyframe while the link took it start their clock once it is taken.
        func lateWait(now: TimeInterval) -> TimeInterval {
            guard head < times.count else { return 0 }
            return max(0, now - max(times[head].at, keyframeTakenAt))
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

    mutating func handed(_ bytes: Int, frameAt: TimeInterval? = nil, indivisibleAt: TimeInterval? = nil,
                         keyframe: Bool = false) {
        if let indivisibleAt {
            indivisibleKeyframe = (sent, sent + UInt64(bytes), indivisibleAt)
        }
        sent += UInt64(bytes)
        if let frameAt {
            video.append(frameAt, keyframe: keyframe)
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
            video.removeOldest(at: now)
        }
        videoEnds.removeFirst(frames)
        return true
    }
}
