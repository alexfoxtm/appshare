import Foundation
import ScreenCaptureKit
import CoreMedia

extension SCStream: ScopedCaptureStream {}

/// Why a Full Screen Mirror stream was not moved to another display in place.
enum MirrorRetargetFailure: Error, Equatable, Sendable {
    /// Refused before ScreenCaptureKit was asked. The stream, its callbacks and the reservation are as
    /// they were: the caller starts cold with the same ticket, which stops this stream first.
    case unsupported(Unsupported)
    /// ScreenCaptureKit was asked. No frame was delivered, this stream is stopped and the slot is empty:
    /// the caller starts cold with the same ticket.
    case failed(Hot)

    enum Unsupported: Equatable, Sendable {
        /// `owned` is not the installed stream.
        case notOwner
        /// The stream was not started with `mirrorBounds`.
        case noEvidence
        /// Another retarget of this stream has not finished.
        case busy
        /// Not a plain scoped display stream, or another size or rate than it was started with.
        case configuration
        /// Not two different displays of one size, or the filter is not the stream's size and scale.
        case geometry
        /// The stream's frames have not all proven they are the source display's.
        case sourceUnproven
        case deadline
    }

    enum Hot: Equatable, Sendable {
        case updateTimedOut
        case updateError(domain: String, code: Int)
        /// No frame proved it was the destination's before the deadline. `last` is what the newest one said.
        case noDestinationFrame(last: MirrorFence.Verdict?)
        /// The stream stopped, or reported a blank or stopped frame, while it was being moved.
        case captureLost
    }
}

/// Runs one ScreenCaptureKit stream (a window or a display) and hands out 420f pixel buffers.
/// The coordinator stops and restarts it whenever the client picks a different source.
final class WindowCapture: NSObject, SCStreamOutput, SCStreamDelegate {
    /// What a stream is showing, for the stats line: a Full Screen Mirror, the whole Desktop, or one window.
    enum Mode: String {
        case mirror, desktop, window
    }

    private let stateLock = NSLock()
    private var stream: SCStream?
    /// Which start owns the slot. Guarded by stateLock.
    private var reservation = VirtualDesktopMode.CaptureReservation()
    private var completeFrameSeen = false
    private var waitsForFirstFrame = false
    /// The bound of the start in flight while it waits for its first complete frame. A frame at or
    /// after it is dropped, never shown. Guarded by stateLock, belongs to stream.
    private var startWatch: CaptureStartWatch?
    private var captureMode: Mode = .desktop   // guarded by stateLock, belongs to stream
    private let queue = DispatchQueue(label: "sill.capture", qos: .userInteractive)
    var onFrame: ((SCStream, CVPixelBuffer, CMTime) -> Void)?
    /// Virtual Desktop only. While set, every complete frame goes here with what ScreenCaptureKit
    /// attached to its sample buffer, and none goes to `onFrame`. Every start sets or clears it.
    var onAttachedFrame: ((SCStream, CVPixelBuffer, CMTime, VirtualDesktopMode.FrameAttachment?) -> Void)?

    struct AdaptiveOptions {
        let scope: UUID
        let bundleID: String?
        /// A whole display: no app to profile, the standard 30 fps quiet floor.
        let display: Bool
        let viewerFPS: Int?
        let enabled: Bool
        let fullCadence: Bool
        let encoderID: ObjectIdentifier
        let isCurrent: () -> Bool
    }

    private typealias Frame = (pixels: CVPixelBuffer, pts: CMTime)

    /// Accessed only on the sample-handler queue. One retained frame and at most one wake.
    private final class AdaptiveCapture {
        let stream: SCStream
        let options: AdaptiveOptions
        let captureFPS: Int
        var enabled: Bool
        var fullCadence: Bool
        var ceiling: Int
        var gate: AdaptiveFrameGate<Frame>?
        var timer: DispatchSourceTimer?
        var deadline: TimeInterval?
        var wakeGeneration: UInt64 = 0
        /// The gate counters already counted, so each tick adds only what is new.
        var recorded = AdaptiveFrameGate<Frame>.Counters()

        init(stream: SCStream, options: AdaptiveOptions, fps: Int) {
            self.stream = stream
            self.options = options
            captureFPS = fps
            enabled = options.enabled
            fullCadence = options.fullCadence
            ceiling = min(fps, options.viewerFPS ?? fps)
            resetGate()
        }

        func resetGate() {
            cancelWake()
            let now = ProcessInfo.processInfo.systemUptime
            if enabled {
                gate = options.display ? AdaptiveFrameGate<Frame>.display(ceiling: ceiling, now: now)
                                       : AdaptiveFrameGate<Frame>(bundleID: options.bundleID, ceiling: ceiling, now: now)
            } else {
                gate = nil
            }
            if fullCadence { _ = gate?.setFullCadence(true, now: now) }
            recorded = gate?.counters ?? .init()
        }

        /// Rate transitions and how long delivered pictures waited, as counters the stats line shows.
        func recordGateCounters() {
            guard let counters = gate?.counters else { return }
            let rates = counters.rateChanges - recorded.rateChanges
            if rates > 0 { Stats.shared.bump("cap.adaptiveRate", by: rates) }
            let holds = counters.holds - recorded.holds
            if holds > 0 { Stats.shared.bump("cap.adaptiveHold", by: holds) }
            let milliseconds = Int(((counters.heldSeconds - recorded.heldSeconds) * 1000).rounded())
            if milliseconds > 0 { Stats.shared.bump("cap.adaptiveHeldMs", by: milliseconds) }
            recorded = counters
        }

        func cancelWake() {
            wakeGeneration &+= 1
            timer?.cancel()
            timer = nil
            deadline = nil
        }
    }

    /// Full Screen Mirror only: what the installed stream's frames have proven about where they are
    /// from. Guarded by stateLock, and rewritten whenever a stream is installed, so the identifier is
    /// never a later stream at the same address.
    private struct MirrorState {
        let stream: ObjectIdentifier
        var fence: MirrorFence
        let fps: Int
        let filterSize: CGSize
        let filterScale: Float
        /// A scoped stream with no crop, exact list, attachment handler or adaptive gate.
        let plain: Bool
        /// The retarget in flight. Until it commits, nothing is delivered and no loss is reported.
        var retarget: UInt64?
        /// The newest destination frame that proved itself while that retarget waits to commit.
        var held: Frame?
        var loss: ScopedLoss?
    }
    private var mirror: MirrorState?
    private var retargetSerial: UInt64 = 0

    private struct Unchecked<Value>: @unchecked Sendable { let value: Value }

    private var adaptive: AdaptiveCapture?
    /// Mirrors the active gate for IDR callers on the network or main queue. Guarded by stateLock.
    private var adaptiveEncoder: ObjectIdentifier?
    /// The stream ended on its own (window closed, permission revoked). Called on an SCK thread.
    var onStopped: ((Error, SCStream, Bool) -> Void)?
    private var exactWindowList = false  // guarded by stateLock, belongs to stream
    /// The configuration this stream started with, kept so a group change updates only its crop
    /// and size (updateConfiguration takes a whole configuration). Guarded by stateLock.
    private var configuration: SCStreamConfiguration?
    /// The filter the running configuration belongs to, so a half-applied group change can be
    /// undone. Guarded by stateLock, belongs to stream.
    private var installedFilter: SCContentFilter?
    /// After a group change, buffers are admitted only once they carry the new picture's size
    /// (CaptureGeometryPolicy.BufferGate): an old buffer is never labelled with the new mapping.
    private var geometryGate = CaptureGeometryPolicy.BufferGate()
    enum ScopedLoss {
        case frameStatus(Int)
        case streamError(Int, recoverable: Bool)
        /// A retargeted mirror stream stopped proving its frames are the display it was moved to.
        case mirrorProof

        var canRestart: Bool {
            if case .streamError(_, let recoverable) = self { return recoverable }
            return false
        }

        var logReason: String {
            switch self {
            case .frameStatus(let status): return "capture.frameStatus.\(status)"
            case .streamError(let code, _): return "capture.streamError.\(code)"
            case .mirrorProof: return "capture.mirrorProof"
            }
        }
    }

    private var scopedUnavailable: ((ScopedLoss) -> Void)?
    private var scopedFailure: ScopedLoss?
    var lastScopedFailure: ScopedLoss? { stateLock.withLock { scopedFailure } }
    var hasCompleteFrame: Bool { stateLock.withLock { stream != nil && completeFrameSeen } }
    /// The stream stopped because macOS refused capture (SCStreamError.userDeclined). Called on an SCK
    /// thread, before the stop is handled.
    var onAccessRefused: (() -> Void)?


    /// `showsCursor`: draw the Mac cursor into the frames. The host passes false: the client draws
    /// the pointer itself (with the Mac's current shape, sent separately), so the video never
    /// carries a round-trip-late cursor. Never change this on a running stream:
    /// `SCStream.updateConfiguration` wedged the stream on macOS 27 (frames stopped, the next
    /// `stopCapture` never returned, and the coordinator's switch flag stayed set for good).
    ///
    /// `sourceRect`: `--virtual-display` only. The part of a display filter to encode, in points in
    /// the display's own coordinate system (origin at its top-left, SCStream.h), i.e. exactly the
    /// staged window's rectangle, so the device gets the window and nothing else. Nil (the default,
    /// and the whole default path) leaves the configuration exactly as it was.
    ///
    /// `width` and `height` are the caller's: the content's points at the knob held to the display's
    /// own pixel scale (CaptureScale), since ScreenCaptureKit draws a window at its display's scale
    /// and never scales it up (`scalesToFit` is left false: a window is only ever scaled down). So a
    /// window asked a pixel larger than it is, an odd side rounded up to even, is drawn 1:1 at the
    /// buffer's top-left with one black column or row past it (`CaptureScale.windowPixels`).
    /// `scaleWords` end the line ("capturing at 1x, the display's own (2x asked)").
    var currentStream: SCStream? { stateLock.withLock { stream } }

    /// Stops `expected` only. A successor that already replaced it keeps running.
    func stop(owned expected: SCStream?) async {
        let (stream, scoped) = stateLock.withLock { () -> (SCStream?, Bool) in
            guard let expected, self.stream === expected else { return (nil, false) }
            let scoped = scopedUnavailable != nil
            self.stream = nil
            self.onFrame = nil
            self.onAttachedFrame = nil
            adaptiveEncoder = nil
            scopedUnavailable = nil
            mirror = nil
            startWatch = nil
            configuration = nil
            installedFilter = nil
            return (expected, scoped)
        }
        await halt(stream, scoped: scoped)
    }

    /// Clears the callback only while `expected` is still the stream, or after that stream is already gone and no successor replaced it.
    func clearFrameHandler(owned expected: SCStream?) {
        stateLock.withLock {
            guard let expected else { return }
            guard stream == nil || stream === expected else { return }
            onFrame = nil
            onAttachedFrame = nil
        }
    }

    /// Takes the slot for a start the caller is about to make, in the caller's own order. The caller
    /// passes the ticket to `start`, which reaches this class only after a suspension.
    func reserveStart() -> UInt64 { stateLock.withLock { reservation.reserve() } }

    /// The owner of the capture is ending. A start that reserved earlier and has not installed its stream
    /// installs nothing after this. The stream that is installed now is the caller's to stop.
    func revokeStarts() { stateLock.withLock { reservation.revoke() } }

    @discardableResult
    func start(filter: SCContentFilter, width: Int, height: Int, fps: Int, showsCursor: Bool, sourceRect: CGRect? = nil,
               exactWindowList: Bool = false, mode: Mode = .desktop,
               scaleWords: String? = nil, waitForFirstFrame: Bool = false,
               scopedUnavailable: ((ScopedLoss) -> Void)? = nil, adaptiveOptions: AdaptiveOptions? = nil,
               frameHandler: ((SCStream, CVPixelBuffer, CMTime) -> Void)? = nil,
               attachedHandler: ((SCStream, CVPixelBuffer, CMTime, VirtualDesktopMode.FrameAttachment?) -> Void)? = nil,
               reserved: UInt64? = nil, mirrorBounds: CGRect? = nil) async throws -> SCStream {
        let config = SCStreamConfiguration()
        config.width = width
        config.height = height
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        config.queueDepth = 5   // headroom: a wedged encoder may keep one buffer forever
        config.showsCursor = showsCursor
        config.colorSpaceName = CGColorSpace.sRGB
        if exactWindowList {
            // Display-bound filters otherwise add child windows that were never in the explicit list.
            guard #available(macOS 14.2, *) else { throw VirtualStage.Failure.captureContentUnavailable }
            config.includeChildWindows = false
        }
        if scopedUnavailable != nil {
            config.capturesAudio = false
            config.ignoreShadowsSingleWindow = true
            config.backgroundColor = Self.black
            if #available(macOS 14.2, *) { config.includeChildWindows = false }
            if #available(macOS 15, *) { config.showMouseClicks = false }
        }
        if let sourceRect {
            config.sourceRect = sourceRect
            config.ignoreShadowsDisplay = true                 // the crop is the window's frame; its shadow would be clipped anyway
            config.backgroundColor = Self.black                  // deterministic black behind the rounded corners
        }
        // The slot is reserved before the first suspension. A start that begins while this one waits
        // takes the reservation, and this one then installs nothing over it.
        // Ownership is checked and the predecessor is taken out of the slot in one locked step, and its
        // frame callbacks with it. A stop that lands while that stream is halting then snapshots no stream
        // and must not leave those callbacks retaining the encoder. A start that was overtaken or revoked
        // while it waited to get here finds its successor's stream in the slot, and leaves it there.
        let taken = stateLock.withLock { () -> (owned: Bool, previous: SCStream?, scoped: Bool, ticket: UInt64) in
            let ticket = reserved ?? reservation.reserve()
            let scoped = self.scopedUnavailable != nil
            let slot = reservation.detach(ticket, from: &self.stream, frame: &self.onFrame, attached: &self.onAttachedFrame)
            if slot.previous != nil {
                adaptiveEncoder = nil
                self.scopedUnavailable = nil
                mirror = nil
                startWatch = nil
            }
            return (slot.owned, slot.previous, scoped, ticket)
        }
        guard taken.owned else { throw CancellationError() }
        let ticket = taken.ticket
        // The predecessor's own stream says whether its stop is held to 2 s: this start's setting is
        // not its.
        if let previous = taken.previous { await halt(previous, scoped: taken.scoped) }
        guard stateLock.withLock({ reservation.owns(ticket) }) else { throw CancellationError() }
        // One fresh bound for everything this start does, made after the predecessor's stop: one
        // computed earlier (before the encoder, a look, or that stop) can already be spent when
        // ScreenCaptureKit is asked, and then startCapture is never called and nothing answers.
        let deadline = ContinuousClock.now + .seconds(CaptureStartWatch.limit)
        let began = ProcessInfo.processInfo.systemUptime
        // ScreenCaptureKit's own calls can block on a wedged capture service (or on the audio side
        // hanging under it). They run inside that bound, on the global queue `ScopedCaptureWait`
        // begins on (never the caller, and never the capture queue the frames arrive on): a setup
        // that never returns is retired by the wait, so the start still answers, and one that
        // finishes after the bound is stopped, never installed.
        let setup = StartSetup()
        do {
            try await ScopedCaptureWait.run(until: deadline) { [weak self] done in
                guard let self else { done(CancellationError()); return }
                do {
                    let stream = SCStream(filter: filter, configuration: config, delegate: self)
                    try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
                    guard setup.offer(stream) else {
                        // The wait is over: a stream this start will never use is not left running.
                        stream.stopCapture { _ in }
                        return
                    }
                    done(nil)
                } catch {
                    done(error)
                }
            }
        } catch {
            if let late = setup.take() { late.stopCapture { _ in } }
            throw error
        }
        guard let stream = setup.take() else { throw ScopedCaptureWait.TimedOut() }
        // `mirrorBounds` only records what this stream's frames say about themselves. Delivery is as
        // it is without it.
        let mirrorState = mirrorBounds.map {
            MirrorState(stream: ObjectIdentifier(stream), fence: MirrorFence(bounds: $0, width: width, height: height), fps: fps,
                        filterSize: filter.contentRect.size, filterScale: filter.pointPixelScale,
                        plain: scopedUnavailable != nil && sourceRect == nil && !exactWindowList && attachedHandler == nil
                            && adaptiveOptions == nil && frameHandler != nil)
        }
        // Register before starting: a stop error that arrives during start must not be swallowed
        // by the identity check in didStopWithError.
        let installed = stateLock.withLock { () -> Bool in
            guard reservation.owns(ticket) else { return false }
            self.stream = stream
            mirror = mirrorState
            self.exactWindowList = exactWindowList
            self.configuration = config
            self.installedFilter = filter
            geometryGate = CaptureGeometryPolicy.BufferGate()
            captureMode = mode
            if let frameHandler { self.onFrame = frameHandler }
            self.onAttachedFrame = attachedHandler
            self.scopedUnavailable = scopedUnavailable
            scopedFailure = nil
            self.waitsForFirstFrame = waitForFirstFrame
            completeFrameSeen = false
            startWatch = waitForFirstFrame ? CaptureStartWatch(beganAt: began) : nil
            adaptiveEncoder = adaptiveOptions.flatMap { $0.enabled ? $0.encoderID : nil }
            return true
        }
        guard installed else { throw CancellationError() }
        queue.async { [weak self] in
            guard let self else { return }
            self.adaptive?.cancelWake()
            self.adaptive = adaptiveOptions.map { AdaptiveCapture(stream: stream, options: $0, fps: fps) }
        }
        do {
            try await stream.startBoundedCapture(until: deadline)
            if waitForFirstFrame { try await awaitFirstFrame(of: stream) }
        } catch {
            stateLock.withLock {
                guard self.stream === stream else { return }
                self.stream = nil
                self.onFrame = nil
                self.onAttachedFrame = nil
                adaptiveEncoder = nil
                self.scopedUnavailable = nil
                mirror = nil
                startWatch = nil
            }
            queue.async(execute: DispatchWorkItem { [weak self] in self?.discardAdaptive(for: stream) })
            // A start that never answered was retired by its bounded wait, and a late answer is
            // retired then. One that answered and delivered no frame is stopped here, with this
            // start's own stream kind. For a stall the stop runs on its own: the slot is empty and
            // the callbacks are cleared, so nothing waits for it, and the answer is not held behind
            // it (the device gives up at 10 s).
            if error is CaptureStartStalled {
                let scoped = scopedUnavailable != nil
                Task.detached { [weak self] in await self?.halt(stream, scoped: scoped) }
            } else if !(error is ScopedCaptureWait.TimedOut) {
                await halt(stream, scoped: scopedUnavailable != nil)
            }
            throw error
        }
        // A newer reservation or a stop during an ordinary start can leave this stream detached
        // when ScreenCaptureKit reports success. Retire only this stream before returning.
        let lostOwnership = stateLock.withLock { () -> Bool in
            guard !reservation.owns(ticket) || (scopedUnavailable == nil && self.stream !== stream) else { return false }
            if self.stream === stream {
                self.stream = nil
                self.onFrame = nil
                self.onAttachedFrame = nil
                adaptiveEncoder = nil
                self.scopedUnavailable = nil
                mirror = nil
                startWatch = nil
            }
            return true
        }
        if lostOwnership {
            await halt(stream, scoped: scopedUnavailable != nil)
            throw CancellationError()
        }
        let crop = sourceRect.map { String(format: " sourceRect (%.0f,%.0f,%.0f,%.0f)", $0.minX, $0.minY, $0.width, $0.height) } ?? ""
        print("Capture started: \(width)×\(height) @\(fps) fps, cursor \(showsCursor ? "in" : "out"), filter \(filter.contentRect.size) scale \(filter.pointPixelScale)"
              + crop + (scaleWords.map { ", " + $0 } ?? ""))
        return stream
    }

    /// Waits, without blocking the caller's actor, for the first complete frame of a start or for
    /// the bound. A frame at or after the bound is dropped by the sample handler and never ends this.
    private func awaitFirstFrame(of stream: SCStream) async throws {
        while true {
            let now = ProcessInfo.processInfo.systemUptime
            let state = stateLock.withLock { () -> (ours: Bool, seen: Bool, stalled: Bool) in
                (self.stream === stream, completeFrameSeen, startWatch?.stalled(at: now) ?? false)
            }
            if !state.ours { throw CancellationError() }
            if state.seen { return }
            if state.stalled {
                print("Capture: no first frame within \(Int(CaptureStartWatch.limit)) s of the start; stopping it. \(CaptureStartWatch.failureNote)")
                throw CaptureStartStalled(limit: CaptureStartWatch.limit)
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// The stream a bounded setup made, shared with the stop of one that finished after the bound.
    private final class StartSetup: @unchecked Sendable {
        private let lock = NSLock()
        private var stream: SCStream?
        private var waiting = true

        /// The setup made `stream`: true when the wait is still waiting, so it is handed over;
        /// false when the wait is over, and the caller stops it.
        func offer(_ stream: SCStream) -> Bool {
            lock.withLock {
                guard waiting else { return false }
                self.stream = stream
                return true
            }
        }

        /// The wait ended: the stream if it was made in time, else nil. A later offer is refused.
        func take() -> SCStream? {
            lock.withLock {
                waiting = false
                defer { stream = nil }
                return stream
            }
        }
    }

    /// Held by the type: `SCStreamConfiguration.backgroundColor` is unowned(unsafe) and would not keep
    /// a temporary alive.
    private static let black = CGColor(gray: 0, alpha: 1)

    func stop() async {
        let (stream, scoped) = stateLock.withLock { () -> (SCStream?, Bool) in
            defer {
                self.stream = nil
                self.onFrame = nil
                self.onAttachedFrame = nil
                adaptiveEncoder = nil
                scopedUnavailable = nil
                mirror = nil
                startWatch = nil
                configuration = nil
                installedFilter = nil
            }
            return (self.stream, scopedUnavailable != nil)
        }
        await halt(stream, scoped: scoped)
    }

    /// Whether `expected` is the installed mirror stream and every complete frame it has produced said,
    /// in its own attachment, that it was the display at `from` (`CGDisplayBounds`, global points).
    func canRetargetMirror(owned expected: SCStream, from: CGRect) -> Bool {
        stateLock.withLock {
            guard stream === expected, let state = mirror, state.stream == ObjectIdentifier(expected), state.plain,
                  state.retarget == nil, adaptiveEncoder == nil, onAttachedFrame == nil, !exactWindowList,
                  scopedUnavailable != nil else { return false }
            return state.fence.provesSource(from)
        }
    }

    /// Moves the running mirror stream to another display of the same size without stopping it, and
    /// returns that same stream once a frame of the destination has reached `frameHandler`.
    ///
    /// The stream's configuration is not touched (`updateConfiguration` wedged capture on macOS 27), so
    /// size, rate, scale and cursor are what it was started with, and anything else is refused before
    /// ScreenCaptureKit is asked. The predecessor's frame callback is dropped in the same locked step
    /// that takes the cut, before the request. From then on a frame is delivered only when its own
    /// attachment proves it (`MirrorFence`), on this stream for as long as it runs. A frame of the display
    /// it left is never delivered to `frameHandler`, whenever it arrives.
    ///
    /// `until` bounds the framework call and the wait for the first destination frame together.
    /// Throws `MirrorRetargetFailure`, or `CancellationError` when `reserved` no longer owns the slot.
    @discardableResult
    func retargetMirror(owned expected: SCStream, filter: SCContentFilter, width: Int, height: Int, fps: Int,
                        from: CGRect, to: CGRect, until deadline: ContinuousClock.Instant,
                        scopedUnavailable: ((ScopedLoss) -> Void)?,
                        frameHandler: ((SCStream, CVPixelBuffer, CMTime) -> Void)?,
                        reserved: UInt64) async throws -> SCStream {
        enum Entry { case cancelled, refused(MirrorRetargetFailure.Unsupported), begun(UInt64) }
        let began = ContinuousClock.now
        let id = ObjectIdentifier(expected)
        let filterSize = filter.contentRect.size, filterScale = filter.pointPixelScale
        let entry = stateLock.withLock { () -> Entry in
            guard reservation.owns(reserved) else { return .cancelled }
            guard stream === expected else { return .refused(.notOwner) }
            guard var state = mirror, state.stream == id else { return .refused(.noEvidence) }
            guard state.retarget == nil else { return .refused(.busy) }
            guard state.plain, adaptiveEncoder == nil, onAttachedFrame == nil, !exactWindowList,
                  self.scopedUnavailable != nil, scopedUnavailable != nil, frameHandler != nil,
                  width == state.fence.width, height == state.fence.height, fps == state.fps else { return .refused(.configuration) }
            guard MirrorFence.retargetable(from: from, to: to),
                  abs(filterSize.width - state.filterSize.width) <= 0.01, abs(filterSize.height - state.filterSize.height) <= 0.01,
                  abs(filterScale - state.filterScale) < 0.001,
                  abs(filterSize.width - to.width) <= 0.01, abs(filterSize.height - to.height) <= 0.01 else { return .refused(.geometry) }
            guard state.fence.provesSource(from) else { return .refused(.sourceUnproven) }
            guard ContinuousClock.now < deadline else { return .refused(.deadline) }
            // Nothing above changed anything. From here the predecessor's callback is gone and no frame
            // displayed up to now can pass, both before ScreenCaptureKit hears of the new filter.
            retargetSerial &+= 1
            state.retarget = retargetSerial
            state.held = nil
            state.loss = nil
            state.fence.retarget(to: to, cut: mach_absolute_time())
            mirror = state
            onFrame = nil
            completeFrameSeen = false
            scopedFailure = nil
            return .begun(retargetSerial)
        }
        let token: UInt64
        switch entry {
        case .cancelled: throw CancellationError()
        case .refused(let reason): throw MirrorRetargetFailure.unsupported(reason)
        case .begun(let serial): token = serial
        }
        let next = Unchecked(value: filter)
        do {
            try await expected.boundedUpdate(until: deadline) { completion in
                expected.updateContentFilter(next.value, completionHandler: completion)
            }
        } catch {
            await retireRetarget(expected, token: token)
            guard stateLock.withLock({ reservation.owns(reserved) }) else { throw CancellationError() }
            switch error as? ScopedCaptureUpdateFailure {
            case .framework(let domain, let code): throw MirrorRetargetFailure.failed(.updateError(domain: domain, code: code))
            case .timedOut, nil: throw MirrorRetargetFailure.failed(.updateTimedOut)
            }
        }
        let updated = ContinuousClock.now
        enum Look { case superseded, lost, ready, waiting(MirrorFence.Verdict?) }
        while true {
            let look = stateLock.withLock { () -> Look in
                guard reservation.owns(reserved) else { return .superseded }
                guard stream === expected, let state = mirror, state.stream == id, state.retarget == token,
                      state.loss == nil else { return .lost }
                if state.held != nil, state.fence.mode == .gated, state.fence.rejections == 0 { return .ready }
                return .waiting(state.fence.lastVerdict)
            }
            switch look {
            case .superseded:
                await retireRetarget(expected, token: token)
                throw CancellationError()
            case .lost:
                await retireRetarget(expected, token: token)
                throw MirrorRetargetFailure.failed(.captureLost)
            case .ready:
                // On the sample queue: the held frame goes out before any frame that follows it.
                if await commitRetarget(expected, token: token, reserved: reserved, scopedUnavailable: scopedUnavailable,
                                        frameHandler: frameHandler) {
                    let done = ContinuousClock.now
                    print("Capture retargeted: \(width)×\(height) @\(fps) fps, filter \(filterSize) scale \(filterScale),"
                          + " update \(Self.milliseconds(began, updated)) ms, first frame \(Self.milliseconds(updated, done)) ms")
                    return expected
                }
            case .waiting(let last):
                guard ContinuousClock.now < deadline else {
                    await retireRetarget(expected, token: token)
                    throw MirrorRetargetFailure.failed(.noDestinationFrame(last: last))
                }
                do { try await Task.sleep(for: .milliseconds(2)) } catch {
                    await retireRetarget(expected, token: token)
                    throw CancellationError()
                }
            }
        }
    }

    private static func milliseconds(_ from: ContinuousClock.Instant, _ to: ContinuousClock.Instant) -> Int {
        let span = from.duration(to: to).components
        return Int(span.seconds) * 1_000 + Int(span.attoseconds / 1_000_000_000_000_000)
    }

    /// Installs the successor's callbacks and hands it the held frame, in one step with the last check
    /// that this retarget still owns the stream and that its newest frame proved itself.
    private func commitRetarget(_ expected: SCStream, token: UInt64, reserved: UInt64,
                                scopedUnavailable: ((ScopedLoss) -> Void)?,
                                frameHandler: ((SCStream, CVPixelBuffer, CMTime) -> Void)?) async -> Bool {
        await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            queue.async(execute: DispatchWorkItem { [weak self] in
                guard let self else { c.resume(returning: false); return }
                let frame = self.stateLock.withLock { () -> Frame? in
                    guard self.reservation.owns(reserved), self.stream === expected, var state = self.mirror,
                          state.stream == ObjectIdentifier(expected), state.retarget == token, state.loss == nil,
                          let held = state.held, state.fence.mode == .gated, state.fence.rejections == 0 else { return nil }
                    state.retarget = nil
                    state.held = nil
                    self.mirror = state
                    self.onFrame = frameHandler
                    self.scopedUnavailable = scopedUnavailable
                    self.completeFrameSeen = true
                    return held
                }
                if let frame {
                    Stats.shared.bump("cap.complete")
                    Stats.shared.bump("cap.mode.mirror")
                    self.deliverFrame(frame.pixels, pts: frame.pts, from: expected)
                }
                c.resume(returning: frame != nil)
            })
        }
    }

    /// A retarget that ScreenCaptureKit was asked for did not finish. The stream may show either
    /// display now, so it is taken out of the slot and stopped, unless something else already took it.
    private func retireRetarget(_ expected: SCStream, token: UInt64) async {
        let took = stateLock.withLock { () -> Bool in
            guard stream === expected, let state = mirror, state.stream == ObjectIdentifier(expected),
                  state.retarget == token else { return false }
            stream = nil
            onFrame = nil
            onAttachedFrame = nil
            adaptiveEncoder = nil
            scopedUnavailable = nil
            mirror = nil
            startWatch = nil
            return true
        }
        if took { await halt(expected, scoped: true) }
    }

    private enum MirrorGate { case pass, held, dropped }

    /// A mirror stream's complete frame, judged by its own attachment. A cold start passes every frame
    /// and only keeps the evidence. A retargeted stream passes a frame only when it proves itself, and
    /// holds the newest such frame until the retarget commits.
    private func gateMirror(_ stream: SCStream, info: [SCStreamFrameInfo: Any]?, pixels: CVPixelBuffer, pts: CMTime) -> MirrorGate {
        let id = ObjectIdentifier(stream)
        guard stateLock.withLock({ stream === self.stream && mirror?.stream == id }) else { return .pass }
        let now = mach_absolute_time()
        let sample = Self.mirrorSample(info, buffer: pixels)
        let (gate, line) = stateLock.withLock { () -> (MirrorGate, String?) in
            // A stream that was replaced meanwhile is refused by the caller's own identity check.
            guard stream === self.stream, var state = mirror, state.stream == id else { return (.pass, nil) }
            let before = (mode: state.fence.mode, proven: state.fence.proven, refuted: state.fence.refuted)
            let (verdict, deliver) = state.fence.observe(sample, now: now)
            defer { mirror = state }
            if before.mode == .observing {
                if verdict == .proven { return (.pass, before.proven == 0 && !before.refuted ? "Capture: mirror frames carry the display rectangle \(state.fence.bounds)" : nil) }
                return (.pass, before.refuted ? nil : "Capture: mirror frames do not prove their display (\(verdict)): expected \(state.fence.bounds)"
                        + " \(state.fence.width)×\(state.fence.height), frame \(before.proven + 1), \(sample.words)")
            }
            if state.retarget != nil {
                guard deliver else { return (.dropped, nil) }
                state.held = (pixels, pts)
                return (.held, nil)
            }
            guard !deliver else { return (.pass, nil) }
            if state.fence.lostProof {
                let loss = ScopedLoss.mirrorProof
                scopedFailure = loss
                scopedUnavailable?(loss)
                return (.dropped, "Capture: retargeted mirror frames stopped proving their display (\(verdict)): expected \(state.fence.bounds), \(sample.words)")
            }
            return (.dropped, nil)
        }
        if let line { print(line) }
        return gate
    }

    /// The attachments the mirror proof reads. A time that is not a whole number is no time.
    private static func mirrorSample(_ info: [SCStreamFrameInfo: Any]?, buffer: CVPixelBuffer) -> MirrorSample {
        let place = attachment(info)
        func number(_ key: SCStreamFrameInfo) -> NSNumber? {
            guard let value = info?[key] as? NSNumber, CFGetTypeID(value) == CFNumberGetTypeID() else { return nil }
            return value
        }
        let displayed = number(.displayTime).flatMap { CFNumberIsFloatType($0) ? nil : $0.uint64Value }
        return MirrorSample(screenRect: place?.screenRect, contentRect: place?.contentRect, contentScale: place?.contentScale,
                            scaleFactor: number(.scaleFactor)?.doubleValue, displayTime: displayed,
                            bufferWidth: CVPixelBufferGetWidth(buffer), bufferHeight: CVPixelBufferGetHeight(buffer))
    }

    private func halt(_ stream: SCStream?, scoped: Bool) async {
        if let stream {
            await stream.stopBoundedCapture(until: scoped ? ContinuousClock.now + .seconds(2) : nil)
        }
        // stopCapture returning does not mean the sample-handler queue has drained. Wait for it,
        // so no late frame reaches the next encoder at the old size. Bounded: a queue wedged in
        // the framework must not hold the caller forever either.
        let queue = self.queue
        try? await ScopedCaptureWait.run(until: ContinuousClock.now + .seconds(1)) { done in
            queue.async(execute: DispatchWorkItem { [weak self] in
                if let stream { self?.discardAdaptive(for: stream) }
                done(nil)
            })
        }
    }

    /// Takes `expected` out of the slot before stopping it: with the slot empty and its callbacks
    /// gone, a late ScreenCaptureKit success cannot reach the encoder or a later mapping.
    private func retire(_ expected: SCStream) {
        stateLock.withLock {
            guard stream === expected else { return }
            stream = nil
            onFrame = nil
            onAttachedFrame = nil
            adaptiveEncoder = nil
            scopedUnavailable = nil
            mirror = nil
            startWatch = nil
            configuration = nil
            installedFilter = nil
        }
    }

    /// Switches the running stream between the shared window alone and its capture group (issue
    /// #340), in place: updateContentFilter, then updateConfiguration for the crop and size.
    ///
    /// Both calls are bounded. A timeout halts the stream: the bound stops the wait, not the
    /// ScreenCaptureKit call, so a late success could still apply the new filter at the old crop
    /// (or the old filter at the new one). A framework error that applied nothing restores the
    /// previous filter; one that cannot be undone halts the stream too. An update that a newer one
    /// has overtaken returns false and publishes nothing.
    ///
    /// `sourceRect` is display-local points (nil for the window alone), `exactWindowList` says the
    /// filter names its windows, and `generation` gates the buffers that follow.
    @discardableResult
    func applyGroup(filter: SCContentFilter, sourceRect: CGRect?, width: Int, height: Int,
                    exactWindowList: Bool, generation: UInt32) async throws -> Bool {
        let (stream, config) = stateLock.withLock { () -> (SCStream?, SCStreamConfiguration?) in
            guard let stream = self.stream, let config = self.configuration else { return (nil, nil) }
            return (stream, config)
        }
        guard let stream, let config, width > 1, height > 1 else { return false }
        let (previousFilter, scoped) = stateLock.withLock { (self.installedFilter, self.scopedUnavailable != nil) }
        // Before the request: any frame displayed up to here is the old picture.
        let cut = mach_absolute_time()
        let deadline = ContinuousClock.now + .seconds(2)
        do {
            try await stream.boundedUpdate(until: deadline) { completion in
                stream.updateContentFilter(filter, completionHandler: completion)
            }
        } catch {
            if (error as? ScopedCaptureUpdateFailure) == .timedOut {
                retire(stream)
                await halt(stream, scoped: scoped)
            }
            throw error
        }
        let before = (width: config.width, height: config.height, sourceRect: config.sourceRect)
        let beforeChildWindows: Bool? = {
            if #available(macOS 14.2, *) { return config.includeChildWindows }
            return nil
        }()
        config.width = width
        config.height = height
        config.sourceRect = sourceRect ?? .null
        if #available(macOS 14.2, *) { config.includeChildWindows = exactWindowList }
        do {
            try await stream.boundedUpdate(until: deadline) { completion in
                stream.updateConfiguration(config, completionHandler: completion)
            }
        } catch {
            // The new filter is installed but the crop and size are not: put the old filter back, and
            // stop the stream if even that fails. Never leave the group filter running at the old
            // geometry.
            let configError = error
            config.width = before.width
            config.height = before.height
            config.sourceRect = before.sourceRect
            if #available(macOS 14.2, *), let beforeChildWindows { config.includeChildWindows = beforeChildWindows }
            // A timed-out update may still land: the framework call is not cancelled. The only safe
            // state then is no stream at all.
            if (configError as? ScopedCaptureUpdateFailure) == .timedOut {
                retire(stream)
                await halt(stream, scoped: scoped)
                throw configError
            }
            var restored = false
            if let previousFilter {
                do {
                    try await stream.boundedUpdate(until: ContinuousClock.now + .seconds(2)) { completion in
                        stream.updateContentFilter(previousFilter, completionHandler: completion)
                    }
                    restored = true
                } catch {
                    restored = false
                }
            }
            if !restored {
                retire(stream)
                await halt(stream, scoped: scoped)
            }
            throw configError
        }
        return stateLock.withLock {
            // A newer update that already began owns the mapping; this one never publishes over it.
            guard self.stream === stream, generation > geometryGate.generation else { return false }
            self.exactWindowList = exactWindowList
            self.installedFilter = filter
            geometryGate.begin(generation: generation, pixelWidth: width, pixelHeight: height, source: 0,
                               cut: cut)
            return true
        }
    }

    func configureAdaptive(scope: UUID?, enabled: Bool, viewerFPS: Int?, fullCadence: Bool) {
        queue.async { [weak self] in
            guard let self, let capture = self.adaptive, scope == nil || capture.options.scope == scope,
                  self.adaptiveIsCurrent(capture) else { return }
            let ceiling = min(capture.captureFPS, viewerFPS ?? capture.captureFPS)
            let now = ProcessInfo.processInfo.systemUptime
            // A toggle replaces the gate (flushing the pending picture first when it goes off);
            // a ceiling or cadence change applies to the same gate, so a probe does not reset the
            // viewer's clock.
            for step in DesktopAdaptive.steps(enabled: enabled, wasEnabled: capture.enabled,
                                              ceiling: ceiling, wasCeiling: capture.ceiling,
                                              fullCadence: fullCadence, wasFullCadence: capture.fullCadence) {
                switch step {
                case .flushPending:
                    if let delivery = capture.gate?.boost(now: now, forcePending: true) {
                        capture.recordGateCounters()
                        self.deliver(delivery, for: capture)
                    }
                case .reset(let enabled, let ceiling, let fullCadence):
                    capture.enabled = enabled
                    capture.fullCadence = fullCadence
                    capture.ceiling = ceiling
                    capture.resetGate()
                    self.stateLock.withLock {
                        guard self.stream === capture.stream else { return }
                        self.adaptiveEncoder = enabled ? capture.options.encoderID : nil
                    }
                case .ceiling(let ceiling):
                    capture.ceiling = ceiling
                    if let delivery = capture.gate?.setCeiling(ceiling, now: now) {
                        capture.recordGateCounters()
                        self.deliver(delivery, for: capture)
                    }
                case .fullCadence(let fullCadence):
                    capture.fullCadence = fullCadence
                    if let delivery = capture.gate?.setFullCadence(fullCadence, now: now) {
                        capture.recordGateCounters()
                        self.deliver(delivery, for: capture)
                    }
                }
            }
        }
    }

    var adaptiveIsEnabled: Bool { stateLock.withLock { adaptiveEncoder != nil } }

    func boostAdaptive(scope: UUID? = nil) {
        guard adaptiveIsEnabled else { return }
        queue.async { [weak self] in
            guard let self, let capture = self.adaptive, scope == nil || capture.options.scope == scope,
                  self.adaptiveIsCurrent(capture),
                  let delivery = capture.gate?.boost(now: ProcessInfo.processInfo.systemUptime) else { return }
            capture.recordGateCounters()
            self.deliver(delivery, for: capture)
        }
    }

    /// An IDR request can use the freshest delayed frame. The encoder identity prevents a
    /// recovery for a previous pipeline from taking the replacement pipeline's buffer.
    func recoverKeyframe(using encoder: HEVCEncoder) {
        let encoderID = ObjectIdentifier(encoder)
        guard stateLock.withLock({ adaptiveEncoder == encoderID }) else {
            encoder.requestKeyframe()
            return
        }
        queue.async { [weak self] in
            guard let self, let capture = self.adaptive, capture.options.encoderID == encoderID else {
                encoder.requestKeyframe()
                return
            }
            guard self.adaptiveIsCurrent(capture) else {
                encoder.requestKeyframe()
                return
            }
            let delivery = capture.gate?.boost(now: ProcessInfo.processInfo.systemUptime, forcePending: true)
            capture.recordGateCounters()
            if case .submit(let frame) = delivery {
                capture.cancelWake()
                Stats.shared.bump("cap.adaptiveRecovery")
                encoder.encode(frame.pixels, pts: frame.pts, forceKeyframe: true)
            } else {
                encoder.requestKeyframe()
            }
        }
    }

    /// The sample's stream and the callback are read together. A sample from the stream this callback replaced does not encode.
    private func deliverFrame(_ pixelBuffer: CVPixelBuffer, pts: CMTime, from source: SCStream) {
        let handler = stateLock.withLock { () -> ((SCStream, CVPixelBuffer, CMTime) -> Void)? in
            guard stream === source else { return nil }
            return onFrame
        }
        handler?(source, pixelBuffer, pts)
    }

    private func discardAdaptive(for stream: SCStream) {
        guard let capture = adaptive, capture.stream === stream else { return }
        capture.cancelWake()
        capture.gate?.cancel()
        adaptive = nil
    }

    private func adaptiveIsCurrent(_ capture: AdaptiveCapture) -> Bool {
        stateLock.withLock { stream === capture.stream } && capture.options.isCurrent()
    }

    private func cancelAdaptiveGate(_ capture: AdaptiveCapture) {
        capture.cancelWake()
        capture.gate?.cancel()
    }

    private func deliver(_ delivery: AdaptiveFrameGate<Frame>.Delivery, for capture: AdaptiveCapture) {
        guard adaptiveIsCurrent(capture) else { cancelAdaptiveGate(capture); return }
        switch delivery {
        case .submit(let frame):
            capture.cancelWake()
            Stats.shared.bump("cap.adaptiveDelivered")
            deliverFrame(frame.pixels, pts: frame.pts, from: capture.stream)
        case .wait(let deadline):
            guard capture.deadline != deadline else { return }
            capture.cancelWake()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            capture.timer = timer
            capture.deadline = deadline
            let generation = capture.wakeGeneration
            timer.setEventHandler { [weak self, weak capture] in
                guard let self, let capture, self.adaptive === capture,
                      capture.wakeGeneration == generation else { return }
                guard self.adaptiveIsCurrent(capture) else { self.cancelAdaptiveGate(capture); return }
                capture.cancelWake()
                if let delivery = capture.gate?.wake(now: ProcessInfo.processInfo.systemUptime) {
                    capture.recordGateCounters()
                    self.deliver(delivery, for: capture)
                }
            }
            timer.schedule(deadline: .now() + max(0, deadline - ProcessInfo.processInfo.systemUptime))
            timer.resume()
        case .none:
            break
        }
    }

    /// ScreenCaptureKit reports damage in surface pixels. Overlapping rectangles intentionally
    /// overcount, which can only keep the stream at full cadence.
    private static func damage(_ raw: Any?, buffer: CVPixelBuffer) -> Double? {
        guard let values = raw as? [NSValue], !values.isEmpty, values.count <= 128 else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        let area = bounds.width * bounds.height
        guard area > 0 else { return nil }
        var changed: CGFloat = 0
        for value in values {
            guard String(cString: value.objCType).hasPrefix("{CGRect=") else { return nil }
            let rect = value.rectValue
            guard rect.origin.x.isFinite, rect.origin.y.isFinite, rect.width.isFinite, rect.height.isFinite,
                  rect.width >= 0, rect.height >= 0 else { return nil }
            let clipped = rect.intersection(bounds)
            if !clipped.isNull { changed += clipped.width * clipped.height }
            if changed >= area { return 1 }
        }
        return changed > 0 ? Double(changed / area) : nil
    }

    /// The rectangles and scale on one sample buffer, as they were attached. SCStream.h does not give the
    /// type of a rectangle value, so the two CoreGraphics forms are read and anything else is absent.
    private static func attachment(_ info: [SCStreamFrameInfo: Any]?) -> VirtualDesktopMode.FrameAttachment? {
        guard let info else { return nil }
        func rect(_ key: SCStreamFrameInfo) -> CGRect? {
            if let value = info[key] as? NSValue, String(cString: value.objCType).hasPrefix("{CGRect=") { return value.rectValue }
            if let dictionary = info[key] as? NSDictionary { return CGRect(dictionaryRepresentation: dictionary as CFDictionary) }
            return nil
        }
        return VirtualDesktopMode.FrameAttachment(screenRect: rect(.screenRect), contentRect: rect(.contentRect),
                                                  contentScale: (info[.contentScale] as? NSNumber)?.doubleValue)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, stateLock.withLock({ stream === self.stream }) else { return }
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let statusRaw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: statusRaw)
        else { Stats.shared.bump("cap.noStatus"); return }
        if status == .blank || status == .suspended || status == .stopped {
            stateLock.withLock {
                guard stream === self.stream else { return }
                // An initial suspension can clear before any pixels are available. The grant
                // waits for a complete frame; a suspension after one is a loss of capture.
                if status == .suspended, waitsForFirstFrame, !completeFrameSeen { return }
                let loss = ScopedLoss.frameStatus(statusRaw)
                if mirror?.retarget != nil, mirror?.stream == ObjectIdentifier(stream) {
                    // A retarget in flight has no owner to tell yet. It fails on this, and its caller
                    // starts cold. A suspension can clear before the destination's first pixels.
                    if status != .suspended { mirror?.loss = loss }
                    return
                }
                scopedFailure = loss
                scopedUnavailable?(loss)
            }
        }
        // .idle frames (nothing changed) are skipped, which is what we want.
        guard status == .complete else { Stats.shared.bump(status == .idle ? "cap.idle" : "cap.status\(statusRaw)"); return }
        guard CMSampleBufferIsValid(sampleBuffer), CMSampleBufferDataIsReady(sampleBuffer),
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { Stats.shared.bump("cap.noPixels"); return }
        // A frame queued before a group change is not the new picture: drop it until one of the new
        // size arrives, so it is never encoded under the new geometry.
        let displayTime = (attachments.first?[.displayTime] as? NSNumber).flatMap {
            CFGetTypeID($0) == CFNumberGetTypeID() && !CFNumberIsFloatType($0) ? $0.uint64Value : nil
        }
        let geometryAdmits = stateLock.withLock {
            geometryGate.admits(pixelWidth: CVPixelBufferGetWidth(pixelBuffer),
                                pixelHeight: CVPixelBufferGetHeight(pixelBuffer), source: 0,
                                displayTime: displayTime)
        }
        guard geometryAdmits else { Stats.shared.bump("cap.geometryHold"); return }
        switch gateMirror(stream, info: attachments.first, pixels: pixelBuffer, pts: CMSampleBufferGetPresentationTimeStamp(sampleBuffer)) {
        case .pass: break
        case .held: Stats.shared.bump("cap.mirrorHeld"); return
        case .dropped: Stats.shared.bump("cap.mirrorDropped"); return
        }
        guard let (first, attached, mode) = stateLock.withLock({ () -> (Bool, ((SCStream, CVPixelBuffer, CMTime, VirtualDesktopMode.FrameAttachment?) -> Void)?, Mode)? in
            guard stream === self.stream else { return nil }
            // A frame at or after the start's bound is late: it is dropped, and the start fails.
            if var watch = startWatch {
                guard watch.frame(at: ProcessInfo.processInfo.systemUptime) else {
                    startWatch = watch
                    Stats.shared.bump("cap.startLateFrame")
                    return nil
                }
                startWatch = nil   // the first frame in time ends the start's watch
            }
            let first = !completeFrameSeen
            completeFrameSeen = true
            return (first, onAttachedFrame, captureMode)
        }) else { return }
        Stats.shared.bump("cap.complete")
        Stats.shared.bump("cap.mode.\(mode.rawValue)")
        if first { print("Capture: first frame \(CVPixelBufferGetWidth(pixelBuffer))×\(CVPixelBufferGetHeight(pixelBuffer))") }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        if let attached {
            // The attachment is read from the buffer that holds these pixels and handed over with them.
            // Nothing holds the frame in between, so it cannot meet another frame's attachment.
            let geometry = Self.attachment(attachments.first)
            if first {
                print("Capture: first frame attached screenRect \(geometry?.screenRect.map { "\($0)" } ?? "none")"
                      + " contentRect \(geometry?.contentRect.map { "\($0)" } ?? "none")"
                      + " contentScale \(geometry?.contentScale.map { "\($0)" } ?? "none")")
            }
            attached(stream, pixelBuffer, pts, geometry)
            return
        }
        if let capture = adaptive, capture.stream === stream {
            guard adaptiveIsCurrent(capture) else { cancelAdaptiveGate(capture); return }
            if capture.gate == nil { deliverFrame(pixelBuffer, pts: pts, from: stream); return }
            let damage = capture.gate?.needsDamage == true
                ? Self.damage(attachments.first?[.dirtyRects], buffer: pixelBuffer) : nil
            if let delivery = capture.gate?.offer((pixelBuffer, pts), damage: damage, now: ProcessInfo.processInfo.systemUptime) {
                capture.recordGateCounters()
                if case .wait = delivery { Stats.shared.bump("cap.adaptiveHeld") }
                deliver(delivery, for: capture)
            }
        } else {
            deliverFrame(pixelBuffer, pts: pts, from: stream)
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        let (current, scoped, exact) = stateLock.withLock { () -> (Bool, Bool, Bool) in
            guard stream === self.stream else { return (false, false, false) }
            self.stream = nil
            self.onFrame = nil
            self.onAttachedFrame = nil
            adaptiveEncoder = nil
            startWatch = nil
            configuration = nil
            installedFilter = nil
            let ns = error as NSError
            let recoverable = ScopedCaptureRecovery.permits(errorDomain: ns.domain, code: ns.code)
            let loss = ScopedLoss.streamError(ns.code, recoverable: recoverable)
            scopedFailure = loss
            // A retarget in flight learns of this from the empty slot and fails. Neither owner is told.
            let retargeting = mirror?.retarget != nil && mirror?.stream == ObjectIdentifier(stream)
            mirror = nil
            if !retargeting { scopedUnavailable?(loss) }
            return (true, scopedUnavailable != nil, exactWindowList)
        }
        print("Capture stream stopped (\(current ? "current" : "replaced")): \(error) — \((error as NSError).userInfo)")
        guard current else { return }   // a stream we already replaced
        queue.async { [weak self] in self?.discardAdaptive(for: stream) }
        if CaptureAccessProbe.isRefusal(error) { onAccessRefused?() }
        if !scoped { onStopped?(error, stream, exact) }
    }
}
