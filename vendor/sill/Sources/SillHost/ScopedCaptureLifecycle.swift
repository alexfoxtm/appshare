import Foundation
import CoreGraphics

/// A finite backoff for an interrupted scoped stream. The owner revalidates the exact grant,
/// window and capture permission around every pause and attempt.
struct ScopedCaptureRecovery {
    private var attempt = 0
    private var recoveredAt: TimeInterval?
    static let stableDuration: TimeInterval = 30
    /// Three tries: each can spend the start's 8 s bound waiting for a first frame, so the whole
    /// recovery stays near the old 28 s (3 × 8 s + 1.75 s of pauses). Six tries would be about a
    /// minute.
    private static let delays: [TimeInterval] = [0.25, 0.5, 1]

    static func permits(errorDomain: String, code: Int) -> Bool {
        errorDomain == "com.apple.ScreenCaptureKit.SCStreamErrorDomain" &&
            [-3802, -3804, -3805, -3811, -3821].contains(code)
    }

    mutating func nextDelay(current: Bool, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> TimeInterval? {
        guard current, now.isFinite else { return nil }
        if let recoveredAt, now - recoveredAt >= Self.stableDuration { attempt = 0 }
        recoveredAt = nil
        guard attempt < Self.delays.count else { return nil }
        defer { attempt += 1 }
        return Self.delays[attempt]
    }

    mutating func recovered(now: TimeInterval) { recoveredAt = now.isFinite ? now : nil }

    /// Whether a restart try wakes the display before it looks for the window. The display the
    /// window is on reads asleep, or none is on, and the lock lets a device's activity wake it.
    /// Sill #453 `081aebd1` (`CaptureRestart.wakesFirst`). A test host counts instead of declaring.
    static func wakesFirst(displayAsleep: Bool, noDisplay: Bool, wakeAllowed: Bool) -> Bool {
        wakeAllowed && (displayAsleep || noDisplay)
    }
}

/// The completion-handler calls shared by ordinary and scoped window capture.
protocol ScopedCaptureStream: AnyObject, Sendable {
    func startCapture(completionHandler: (@Sendable (Error?) -> Void)?)
    func stopCapture(completionHandler: (@Sendable (Error?) -> Void)?)
}

extension ScopedCaptureStream {
    func startBoundedCapture(until requestedDeadline: ContinuousClock.Instant? = nil) async throws {
        let deadline = requestedDeadline ?? ContinuousClock.now + .seconds(5)
        do {
            try await ScopedCaptureWait.run(until: deadline, begin: { completion in
                if ContinuousClock.now < deadline { self.startCapture(completionHandler: completion) }
            }, lateSuccess: { [weak self] in self?.retireCapture() })
        } catch let error as ScopedCaptureWait.TimedOut {
            // Even if the framework never reports the result, try to stop this stream. A start
            // that succeeds later gets another stop because the first can precede that success.
            retireCapture()
            throw error
        }
    }

    func stopBoundedCapture(until requestedDeadline: ContinuousClock.Instant? = nil) async {
        let deadline = requestedDeadline ?? ContinuousClock.now + .seconds(3)
        try? await ScopedCaptureWait.run(until: deadline, begin: { self.stopCapture(completionHandler: $0) })
    }

    /// One more completion-handler call on a stream that is already running (a content-filter update),
    /// held to `deadline` like a start. Nothing is retired here: the caller owns the stream and stops it
    /// when this throws, so a framework success that arrives late lands on a stream that is already gone.
    func boundedUpdate(until deadline: ContinuousClock.Instant,
                       _ begin: @escaping @Sendable (@escaping @Sendable (Error?) -> Void) -> Void) async throws {
        do {
            try await ScopedCaptureWait.run(until: deadline, begin: { completion in
                if ContinuousClock.now < deadline { begin(completion) }
            })
        } catch is ScopedCaptureWait.TimedOut {
            throw ScopedCaptureUpdateFailure.timedOut
        } catch {
            let ns = error as NSError
            throw ScopedCaptureUpdateFailure.framework(domain: ns.domain, code: ns.code)
        }
    }

    private func retireCapture() {
        DispatchQueue.global().async { self.stopCapture(completionHandler: nil) }
    }
}

/// How a bounded update of a running stream ended when it did not succeed.
enum ScopedCaptureUpdateFailure: Error, Equatable, Sendable {
    case timedOut
    case framework(domain: String, code: Int)
}

/// What one complete ScreenCaptureKit sample says about itself, read from the buffer that holds its pixels.
struct MirrorSample: Equatable, Sendable {
    /// `SCStreamFrameInfoScreenRect`: "the onscreen location of the captured content".
    var screenRect: CGRect?
    /// `SCStreamFrameInfoContentRect`: "the size and location of content in points in surface".
    var contentRect: CGRect?
    /// `SCStreamFrameInfoContentScale`: "from original content size to its size in surface".
    var contentScale: Double?
    /// `SCStreamFrameInfoScaleFactor`: the display's pixel to point factor.
    var scaleFactor: Double?
    /// `SCStreamFrameInfoDisplayTime`: mach absolute time "when the frame was displayed by the window server".
    var displayTime: UInt64?
    var bufferWidth: Int
    var bufferHeight: Int

    /// Geometry and numbers only, for the one log line that says why a stream's frames prove nothing.
    var words: String {
        func rect(_ r: CGRect?) -> String { r.map { "(\($0.minX),\($0.minY),\($0.width),\($0.height))" } ?? "none" }
        return "screenRect \(rect(screenRect)) contentRect \(rect(contentRect))"
            + " contentScale \(contentScale.map { "\($0)" } ?? "none") scaleFactor \(scaleFactor.map { "\($0)" } ?? "none")"
            + " displayTime \(displayTime == nil ? "none" : "numeric") buffer \(bufferWidth)×\(bufferHeight)"
    }
}

/// The proof that a display stream's frames are one display's pixels, kept per stream.
///
/// A Full Screen Mirror stream that is retargeted in place (`SCStream.updateContentFilter`) keeps its
/// sample queue, so samples of the display it left can still arrive after the request. Nothing in
/// SCStream.h says the update is atomic with the frames, so no frame is trusted for where it arrived
/// or when: each one has to say, in its own attachment, that it is the destination display's rectangle
/// in the window server's global points, at the stream's own size and scale, displayed after the cut
/// taken before the framework was asked, and later than the frame before it.
///
/// Two displays never share global points, and two of equal size cannot both sit at the origin. So a
/// framework that reported display-local rectangles would fail one side: the evidence of a source that
/// is away from the origin, or the match of a destination that is. Either way no frame is admitted.
///
/// A cold start only collects evidence (`observing`): every frame is still delivered, and one frame
/// that does not prove itself ends the evidence for that stream for good.
struct MirrorFence: Equatable, Sendable {
    enum Mode: Equatable, Sendable {
        /// A cold start. Frames are delivered whatever they say.
        case observing
        /// An update was requested. Nothing is delivered until a destination frame proves itself.
        case awaiting
        /// Retargeted. Only frames that prove themselves are delivered.
        case gated
    }

    enum Verdict: Equatable, Sendable {
        case proven
        /// An attachment this proof needs is missing.
        case unavailable
        /// The attachment is not a rectangle, scale or time, or is not this stream's size or scale.
        case incompatible
        /// A well-formed frame of some other place.
        case mismatched
        /// Displayed before the cut, not after the frame before it, or stamped in the future.
        case stale
    }

    /// The display's rectangle in global points (`CGDisplayBounds`).
    private(set) var bounds: CGRect
    /// The stream's configured size in pixels. A retarget never changes it.
    let width: Int
    let height: Int
    private(set) var mode: Mode = .observing
    /// Frames displayed at or before this are not the destination's. Zero on a cold start.
    private(set) var cut: UInt64 = 0
    private(set) var lastDisplayTime: UInt64 = 0
    /// Scales of the first proven frame. Every later frame, on either display, has to carry the same.
    private(set) var scales: (content: Double, factor: Double)?
    private(set) var proven: UInt64 = 0
    private(set) var refuted = false
    private(set) var rejections = 0
    private(set) var lastVerdict: Verdict?

    /// Frames in a row that may fail the gate before the capture is reported lost.
    static let rejectionLimit = 30

    init(bounds: CGRect, width: Int, height: Int) {
        self.bounds = bounds
        self.width = width
        self.height = height
    }

    static func == (a: MirrorFence, b: MirrorFence) -> Bool {
        a.bounds == b.bounds && a.width == b.width && a.height == b.height && a.mode == b.mode && a.cut == b.cut
            && a.lastDisplayTime == b.lastDisplayTime && a.scales?.content == b.scales?.content
            && a.scales?.factor == b.scales?.factor && a.proven == b.proven && a.refuted == b.refuted
            && a.rejections == b.rejections && a.lastVerdict == b.lastVerdict
    }

    /// Every complete frame so far, and at least one, was this display's. A gated stream also needs its
    /// newest frame to have passed.
    func provesSource(_ source: CGRect) -> Bool {
        guard Self.known(source), Self.same(source, bounds), proven > 0, !refuted else { return false }
        switch mode {
        case .observing: return true
        case .awaiting: return false
        case .gated: return rejections == 0
        }
    }

    /// Two different displays of one size, as the window server places them.
    static func retargetable(from: CGRect, to: CGRect) -> Bool {
        guard known(from), known(to), !same(from, to), !from.intersects(to) else { return false }
        return abs(from.width - to.width) <= tolerance && abs(from.height - to.height) <= tolerance
    }

    /// The stream now has to show `destination`. `cut` is read before ScreenCaptureKit is asked.
    mutating func retarget(to destination: CGRect, cut: UInt64) {
        bounds = destination
        mode = .awaiting
        self.cut = max(cut, lastDisplayTime)
        proven = 0
        rejections = 0
        lastVerdict = nil
    }

    /// Whether this frame may be delivered. `now` is the mach time the sample was received.
    mutating func observe(_ sample: MirrorSample, now: UInt64) -> (verdict: Verdict, deliver: Bool) {
        let verdict = self.verdict(sample, now: now)
        lastVerdict = verdict
        if verdict == .proven {
            proven &+= 1
            rejections = 0
            if let time = sample.displayTime { lastDisplayTime = time }
            if scales == nil, let content = sample.contentScale, let factor = sample.scaleFactor { scales = (content, factor) }
            if mode == .awaiting { mode = .gated }
            return (verdict, true)
        }
        switch mode {
        case .observing:
            refuted = true
            return (verdict, true)
        case .awaiting:
            return (verdict, false)
        case .gated:
            rejections += 1
            return (verdict, false)
        }
    }

    /// The gate has refused this many frames in a row, counted once.
    var lostProof: Bool { mode == .gated && rejections == Self.rejectionLimit }

    private func verdict(_ sample: MirrorSample, now: UInt64) -> Verdict {
        guard let screen = sample.screenRect, let content = sample.contentRect, let contentScale = sample.contentScale,
              let factor = sample.scaleFactor, let displayed = sample.displayTime else { return .unavailable }
        guard Self.known(screen), Self.known(content), contentScale.isFinite, contentScale > 0,
              factor.isFinite, factor >= 1, factor <= 4, width > 0, height > 0 else { return .incompatible }
        // The buffer is the stream's configured size, and the content fills it from its origin.
        guard sample.bufferWidth == width, sample.bufferHeight == height,
              abs(content.minX) <= 1, abs(content.minY) <= 1,
              abs(content.width * Double(height) - content.height * Double(width)) <= Double(max(width, height)) else {
            return .incompatible
        }
        // The content's own size in points is the place it says it was shown at (VirtualDesktopMode.frameProof).
        guard abs(content.width / contentScale - screen.width) <= 1,
              abs(content.height / contentScale - screen.height) <= 1 else { return .incompatible }
        if let scales {
            guard abs(scales.content - contentScale) < 0.001, abs(scales.factor - factor) < 0.001 else { return .incompatible }
        }
        guard Self.same(screen, bounds) else { return .mismatched }
        guard displayed > 0, displayed <= now, displayed > cut else { return .stale }
        guard mode == .observing ? displayed >= lastDisplayTime : displayed > lastDisplayTime else { return .stale }
        return .proven
    }

    private static let tolerance: CGFloat = 0.01

    private static func known(_ rect: CGRect) -> Bool {
        !rect.isNull && !rect.isInfinite && rect.origin.x.isFinite && rect.origin.y.isFinite
            && rect.width.isFinite && rect.height.isFinite && rect.width > 0 && rect.height > 0
    }

    private static func same(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }
}

final class ScopedCaptureWait: @unchecked Sendable {
    struct TimedOut: Error {}

    private typealias Continuation = CheckedContinuation<Void, Error>
    private enum State {
        case pending(Continuation)
        case expired
        case finished
    }

    private let lock = NSLock()
    private var state: State
    private let deadline: ContinuousClock.Instant

    private init(_ continuation: Continuation, deadline: ContinuousClock.Instant) {
        state = .pending(continuation)
        self.deadline = deadline
    }

    static func run(until deadline: ContinuousClock.Instant,
                    begin: @escaping @Sendable (@escaping @Sendable (Error?) -> Void) -> Void,
                    lateSuccess: @escaping @Sendable () -> Void = {}) async throws {
        try await withCheckedThrowingContinuation { continuation in
            let wait = ScopedCaptureWait(continuation, deadline: deadline)
            Task.detached {
                try? await Task.sleep(until: deadline, clock: .continuous)
                wait.expire()
            }
            // A slow framework entry point must also be unable to hold up the caller.
            DispatchQueue.global(qos: .userInitiated).async {
                begin { error in
                    if wait.complete(error) { lateSuccess() }
                }
            }
        }
    }

    private func expire() {
        let continuation = lock.withLock { () -> Continuation? in
            guard case .pending(let continuation) = state else { return nil }
            state = .expired
            return continuation
        }
        continuation?.resume(throwing: TimedOut())
    }

    private func complete(_ error: Error?) -> Bool {
        let (continuation, expired) = lock.withLock { () -> (Continuation?, Bool) in
            switch state {
            case .pending(let continuation):
                state = .finished
                return (continuation, ContinuousClock.now >= deadline)
            case .expired:
                state = .finished
                return (nil, true)
            case .finished:
                return (nil, false)
            }
        }
        if expired {
            continuation?.resume(throwing: TimedOut())
        } else if let error {
            continuation?.resume(throwing: error)
        } else {
            continuation?.resume()
        }
        return expired && error == nil
    }
}
