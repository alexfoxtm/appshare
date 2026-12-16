import Foundation

/// The one bound of a capture start: from the call to the first complete frame.
///
/// ScreenCaptureKit's `startCapture` may never call back (a wedged capture service, or a Mac whose
/// audio side hangs the framework under it), and a stream that answers but delivers no frame leaves
/// a device with no picture and no words. Both end here as a stall at `limit`, which is longer than
/// a cold start on a loaded Mac. Once a complete frame has come, later silence is a static screen,
/// not a stall: nothing here times that out.
///
/// Pure: seconds from the caller's clock, so a check drives it with a fake one.
struct CaptureStartWatch: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        /// ScreenCaptureKit has not answered yet.
        case waiting
        /// It answered, but no complete frame has come.
        case running
        /// A complete frame came in time: the start is done and is never judged again.
        case live
        /// The limit passed first. Nothing from this start is shown.
        case stalled
    }

    /// The words the Mac's log, its menu and the device read when a start stalls.
    static let failureNote = "Screen capture didn’t start. Restart this Mac if it keeps happening."
    /// About 8 s: longer than a cold start on a loaded Mac, short enough not to leave a person guessing.
    static let limit: TimeInterval = 8

    let limit: TimeInterval
    let beganAt: TimeInterval
    private(set) var phase: Phase = .waiting

    init(beganAt: TimeInterval, limit: TimeInterval = Self.limit) {
        self.beganAt = beganAt
        self.limit = limit
    }

    /// When the start is judged a stall. A negative limit still stalls at once, never before the start.
    var deadline: TimeInterval { beganAt + max(0, limit) }

    /// ScreenCaptureKit answered without an error. The answer alone is not a picture.
    mutating func startAnswered(at now: TimeInterval) {
        guard phase == .waiting else { return }
        phase = now >= deadline ? .stalled : .running
    }

    /// A complete frame arrived: whether it may be shown. The first one in time ends the start; one
    /// at or after the deadline is late and never shown, even if the stream keeps running.
    mutating func frame(at now: TimeInterval) -> Bool {
        switch phase {
        case .live: return true
        case .stalled: return false
        case .waiting, .running:
            guard now < deadline else { phase = .stalled; return false }
            phase = .live
            return true
        }
    }

    /// Whether the start has spent its limit without a first frame. True for good once it has.
    func stalled(at now: TimeInterval) -> Bool {
        switch phase {
        case .stalled: return true
        case .waiting, .running: return now >= deadline
        case .live: return false
        }
    }
}

/// A start that ScreenCaptureKit answered, or never did, but that delivered no first complete
/// frame within `CaptureStartWatch.limit`. The stream is stopped and the slot is empty when it is
/// thrown, so the caller only has to say so.
struct CaptureStartStalled: Error, Equatable, CustomStringConvertible {
    let limit: TimeInterval

    var description: String { "no first frame within \(Int(limit)) s of the start" }
}
