import Foundation

/// One viewer's delivery evidence since the last sweep. Auto owns the dwell times.
struct MirrorPressure {
    enum Reading: Equatable, Sendable { case healthy, pressured, idle }

    private let creditFloor: UInt64
    private var withheldAtStart: Int
    private var acknowledgedVideo = false
    private var drainedVideo = false

    /// The connection and its credit offsets can outlive the picture generation.
    init(credit: ViewerCredit? = nil, withheld: Int = 0) {
        creditFloor = credit?.sent ?? 0
        withheldAtStart = withheld
    }

    mutating func acknowledged(_ credit: ViewerCredit) {
        if let end = credit.justAcked.last?.end, end > creditFloor { acknowledgedVideo = true }
    }

    mutating func drainedLegacyFrame() {
        drainedVideo = true
    }

    mutating func sample(pacing: FramePacing.State, withheld: Int, backlog: FramePacing.Backlog,
                         credit: ViewerCredit?, waiting: Bool, bitrate: Int,
                         allowance: TimeInterval, now: TimeInterval) -> Reading {
        defer {
            withheldAtStart = 0
            acknowledgedVideo = false
            drainedVideo = false
        }
        if credit?.confirmed == false { return .idle }
        if withheld > withheldAtStart || pacing.recovering { return .pressured }
        guard !pacing.awaitingFirst else { return .idle }

        if let credit {
            // Normal in-flight video can overlap every sweep. Only charge the bytes
            // outside a progressing keyframe's separate allowance against its window.
            let behind = (credit.video.count > 0 || waiting)
                && !credit.fits(0, bitrate: bitrate, followingKeyframe: credit.advancingKeyframe(now: now))
            if behind || credit.congestedSeconds > 0 || credit.staleVideo(now: now, allowance: allowance) {
                return .pressured
            }
            return acknowledgedVideo && !waiting ? .healthy : .idle
        }

        if backlog.oldestWait >= FramePacing.homeLate || backlog.lateWait > FramePacing.homeLate {
            return .pressured
        }
        return drainedVideo && backlog.frames == 0 ? .healthy : .idle
    }
}
