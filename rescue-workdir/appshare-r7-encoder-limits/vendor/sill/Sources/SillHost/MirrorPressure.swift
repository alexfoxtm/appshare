import Foundation

/// Whether one Mirror viewer's picture is under sustained pressure, read from the evidence its
/// per-client frame pacing and viewer credit already keep. It never starts a timer: StreamServer
/// calls `sample` once a second from its sweep, for the primary Mirror and for each independent one.
///
/// A sample that proves nothing (a still picture, a viewer that sent no frame) reads idle, which is
/// neither pressured nor healthy: idle never clears congestion, and a viewer that dropped frames
/// stays pressured until frames are delivered again for `sustainedSeconds`.
enum MirrorPressure {
    /// Whole seconds of the same reading before it is reported.
    static let sustainedSeconds = 2
    /// FramePacing's own time cap (`homeLate`): a frame waiting this long is late.
    static let lateSeconds: TimeInterval = 1

    /// One second of a viewer's pacing and credit evidence. The caller fills what it has.
    struct Evidence: Equatable {
        /// Frames the Mirror offered this second: sent plus withheld.
        var offered = 0
        /// Frames it withheld this second (dropped, or waiting behind the link).
        var withheld = 0
        /// Frames still queued, and the oldest one's age (FramePacing.Backlog).
        var queuedFrames = 0
        var oldestWait: TimeInterval = 0
        /// The oldest frame's wait counted from the keyframe ahead of it (the time cap's clock).
        var lateWait: TimeInterval = 0
        var pendingBytes = 0
        /// The viewer's credit window, when it has credit.
        var creditWindow: Int?
        var creditConfirmed = false
        /// Old video the link is not draining (ViewerCredit.staleVideo).
        var creditStale = false
        /// Two congested seconds or more: ViewerCredit has measured the link's rate.
        var creditCongested = false
        /// The pacing needs a keyframe: a frame was lost or the picture must restart.
        var recovering = false
        /// Nothing delivered yet: a first keyframe is still owed.
        var awaitingFirst = false
    }

    /// One viewer's samples. Keyed by the Mirror generation: a new generation starts over.
    struct State {
        private var generation: UUID?
        private var lastSampleSecond: Int?
        private var reported: Bool?
        private var pressuredSeconds = 0
        private var healthySeconds = 0

        /// What to report for this sample, if it changed: true pressured, false healthy, nil
        /// nothing new. A nil `generation` is no active Mirror: it changes nothing.
        mutating func sample(generation: UUID?, _ evidence: Evidence, now: TimeInterval) -> Bool? {
            guard let generation else { return nil }
            if generation != self.generation {
                self = State()
                self.generation = generation
            }
            // At most once a second: the sweep is a second apart, and a second reading in the
            // same wall-clock second would double a streak.
            let second = Int(now.rounded(.down))
            guard second != lastSampleSecond else { return nil }
            lastSampleSecond = second
            switch MirrorPressure.reading(evidence) {
            case .pressured:
                healthySeconds = 0
                pressuredSeconds += 1
                if pressuredSeconds >= MirrorPressure.sustainedSeconds { return report(true) }
            case .healthy:
                pressuredSeconds = 0
                healthySeconds += 1
                if healthySeconds >= MirrorPressure.sustainedSeconds { return report(false) }
            case .idle:
                // No delivery to judge: idle is not health, and it keeps congestion.
                healthySeconds = 0
            }
            return nil
        }

        private mutating func report(_ value: Bool) -> Bool? {
            guard reported != value else { return nil }
            reported = value
            return value
        }
    }

    private enum Reading { case pressured, healthy, idle }

    private static func reading(_ e: Evidence) -> Reading {
        let creditBehind = e.creditConfirmed && e.creditWindow.map { e.pendingBytes > $0 } == true
        let backlogged = e.oldestWait >= lateSeconds || e.lateWait > lateSeconds
        if backlogged || e.withheld > 0 || e.recovering
            || e.creditStale || e.creditCongested || creditBehind {
            return .pressured
        }
        // Healthy needs frames delivered and nothing left behind them. A queued frame, a first
        // keyframe still owed or unconfirmed credit is not yet proof either way.
        if e.offered > 0, e.withheld == 0, e.queuedFrames == 0, !e.awaitingFirst,
           e.creditWindow == nil || e.creditConfirmed {
            return .healthy
        }
        return .idle
    }
}
