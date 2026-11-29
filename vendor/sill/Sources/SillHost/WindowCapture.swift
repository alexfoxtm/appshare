import Foundation
import ScreenCaptureKit
import CoreMedia

extension SCStream: ScopedCaptureStream {}

/// Runs one ScreenCaptureKit stream (a window or a display) and hands out 420f pixel buffers.
/// The coordinator stops and restarts it whenever the client picks a different source.
final class WindowCapture: NSObject, SCStreamOutput, SCStreamDelegate {
    private let stateLock = NSLock()
    private var stream: SCStream?
    private var completeFrameSeen = false
    private var waitsForFirstFrame = false
    private let queue = DispatchQueue(label: "sill.capture", qos: .userInteractive)
    var onFrame: ((CVPixelBuffer, CMTime) -> Void)?

    struct AdaptiveOptions {
        let scope: UUID
        let bundleID: String?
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
            gate = enabled ? AdaptiveFrameGate(bundleID: options.bundleID, ceiling: ceiling, now: now) : nil
            if fullCadence { _ = gate?.setFullCadence(true, now: now) }
        }

        func cancelWake() {
            wakeGeneration &+= 1
            timer?.cancel()
            timer = nil
            deadline = nil
        }
    }

    private var adaptive: AdaptiveCapture?
    /// Mirrors the active gate for IDR callers on the network or main queue. Guarded by stateLock.
    private var adaptiveEncoder: ObjectIdentifier?
    /// The stream ended on its own (window closed, permission revoked). Called on an SCK thread.
    var onStopped: ((Error) -> Void)?
    enum ScopedLoss {
        case frameStatus(Int)
        case streamError(Int, recoverable: Bool)

        var canRestart: Bool {
            if case .streamError(_, let recoverable) = self { return recoverable }
            return false
        }

        var logReason: String {
            switch self {
            case .frameStatus(let status): return "capture.frameStatus.\(status)"
            case .streamError(let code, _): return "capture.streamError.\(code)"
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
    func start(filter: SCContentFilter, width: Int, height: Int, fps: Int, showsCursor: Bool, sourceRect: CGRect? = nil,
               scaleWords: String? = nil, waitForFirstFrame: Bool = false, scopedDeadline: ContinuousClock.Instant? = nil,
               scopedUnavailable: ((ScopedLoss) -> Void)? = nil, adaptiveOptions: AdaptiveOptions? = nil) async throws {
        let config = SCStreamConfiguration()
        config.width = width
        config.height = height
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        config.queueDepth = 5   // headroom: a wedged encoder may keep one buffer forever
        config.showsCursor = showsCursor
        config.colorSpaceName = CGColorSpace.sRGB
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

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        // Register before starting: a stop error that arrives during start must not be swallowed
        // by the identity check in didStopWithError.
        stateLock.withLock {
            self.stream = stream
            self.scopedUnavailable = scopedUnavailable
            scopedFailure = nil
            self.waitsForFirstFrame = waitForFirstFrame
            completeFrameSeen = false
            adaptiveEncoder = adaptiveOptions.flatMap { $0.enabled ? $0.encoderID : nil }
        }
        queue.sync {
            adaptive?.cancelWake()
            adaptive = adaptiveOptions.map { AdaptiveCapture(stream: stream, options: $0, fps: fps) }
        }
        do {
            if let scopedDeadline {
                try await stream.startScopedCapture(until: scopedDeadline)
            } else {
                try await stream.startCapture()
            }
        } catch {
            stateLock.withLock {
                if self.stream === stream { self.stream = nil; adaptiveEncoder = nil }
            }
            queue.async(execute: DispatchWorkItem { [weak self] in self?.discardAdaptive(for: stream) })
            throw error
        }
        let crop = sourceRect.map { String(format: " sourceRect (%.0f,%.0f,%.0f,%.0f)", $0.minX, $0.minY, $0.width, $0.height) } ?? ""
        print("Capture started: \(width)×\(height) @\(fps) fps, cursor \(showsCursor ? "in" : "out"), filter \(filter.contentRect.size) scale \(filter.pointPixelScale)"
              + crop + (scaleWords.map { ", " + $0 } ?? ""))
    }

    /// Held by the type: `SCStreamConfiguration.backgroundColor` is unowned(unsafe) and would not keep
    /// a temporary alive.
    private static let black = CGColor(gray: 0, alpha: 1)

    func stop() async {
        let (stream, scoped) = stateLock.withLock { () -> (SCStream?, Bool) in
            defer {
                self.stream = nil
                adaptiveEncoder = nil
                scopedUnavailable = nil
            }
            return (self.stream, scopedUnavailable != nil)
        }
        if let stream {
            if scoped {
                await stream.stopScopedCapture(until: ContinuousClock.now + .seconds(2))
            } else {
                try? await stream.stopCapture()
            }
        }
        // stopCapture returning does not mean the sample-handler queue has drained. Wait for it,
        // so no late frame reaches the next encoder at the old size.
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            queue.async(execute: DispatchWorkItem { [weak self] in
                if let stream { self?.discardAdaptive(for: stream) }
                c.resume()
            })
        }
    }

    func configureAdaptive(scope: UUID, enabled: Bool, viewerFPS: Int?, fullCadence: Bool) {
        queue.async { [weak self] in
            guard let self, let capture = self.adaptive, capture.options.scope == scope,
                  self.adaptiveIsCurrent(capture) else { return }
            let ceiling = min(capture.captureFPS, viewerFPS ?? capture.captureFPS)
            let now = ProcessInfo.processInfo.systemUptime
            if enabled != capture.enabled {
                if !enabled, let delivery = capture.gate?.boost(now: now, forcePending: true) {
                    self.deliver(delivery, for: capture)
                }
                capture.enabled = enabled
                capture.fullCadence = fullCadence
                capture.ceiling = ceiling
                capture.resetGate()
                self.stateLock.withLock {
                    guard self.stream === capture.stream else { return }
                    self.adaptiveEncoder = enabled ? capture.options.encoderID : nil
                }
                return
            }
            // Apply both changes to the same gate. A probe does not reset the viewer’s clock.
            if ceiling != capture.ceiling {
                capture.ceiling = ceiling
                if let delivery = capture.gate?.setCeiling(ceiling, now: now) { self.deliver(delivery, for: capture) }
            }
            if fullCadence != capture.fullCadence {
                capture.fullCadence = fullCadence
                if let delivery = capture.gate?.setFullCadence(fullCadence, now: now) { self.deliver(delivery, for: capture) }
            }
        }
    }

    var adaptiveIsEnabled: Bool { stateLock.withLock { adaptiveEncoder != nil } }

    func boostAdaptive(scope: UUID) {
        guard adaptiveIsEnabled else { return }
        queue.async { [weak self] in
            guard let self, let capture = self.adaptive, capture.options.scope == scope,
                  self.adaptiveIsCurrent(capture),
                  let delivery = capture.gate?.boost(now: ProcessInfo.processInfo.systemUptime) else { return }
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
            guard self.adaptiveIsCurrent(capture) else { return }
            let delivery = capture.gate?.boost(now: ProcessInfo.processInfo.systemUptime, forcePending: true)
            if case .submit(let frame) = delivery {
                capture.cancelWake()
                Stats.shared.bump("cap.adaptiveRecovery")
                encoder.encode(frame.pixels, pts: frame.pts, forceKeyframe: true)
            } else {
                encoder.requestKeyframe()
            }
        }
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
            onFrame?(frame.pixels, frame.pts)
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
                scopedFailure = loss
                scopedUnavailable?(loss)
            }
        }
        // .idle frames (nothing changed) are skipped, which is what we want.
        guard status == .complete else { Stats.shared.bump(status == .idle ? "cap.idle" : "cap.status\(statusRaw)"); return }
        guard CMSampleBufferIsValid(sampleBuffer), CMSampleBufferDataIsReady(sampleBuffer),
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { Stats.shared.bump("cap.noPixels"); return }
        guard let first = stateLock.withLock({ () -> Bool? in
            guard stream === self.stream else { return nil }
            let first = !completeFrameSeen
            completeFrameSeen = true
            return first
        }) else { return }
        Stats.shared.bump("cap.complete")
        if first { print("Capture: first frame \(CVPixelBufferGetWidth(pixelBuffer))×\(CVPixelBufferGetHeight(pixelBuffer))") }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        if let capture = adaptive, capture.stream === stream {
            guard adaptiveIsCurrent(capture) else { cancelAdaptiveGate(capture); return }
            if capture.gate == nil { onFrame?(pixelBuffer, pts); return }
            let damage = capture.gate?.needsDamage == true
                ? Self.damage(attachments.first?[.dirtyRects], buffer: pixelBuffer) : nil
            if let delivery = capture.gate?.offer((pixelBuffer, pts), damage: damage, now: ProcessInfo.processInfo.systemUptime) {
                if case .wait = delivery { Stats.shared.bump("cap.adaptiveHeld") }
                deliver(delivery, for: capture)
            }
        } else {
            onFrame?(pixelBuffer, pts)
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        let (current, scoped) = stateLock.withLock { () -> (Bool, Bool) in
            guard stream === self.stream else { return (false, false) }
            self.stream = nil
            adaptiveEncoder = nil
            let ns = error as NSError
            let recoverable = ScopedCaptureRecovery.permits(errorDomain: ns.domain, code: ns.code)
            let loss = ScopedLoss.streamError(ns.code, recoverable: recoverable)
            scopedFailure = loss
            scopedUnavailable?(loss)
            return (true, scopedUnavailable != nil)
        }
        print("Capture stream stopped (\(current ? "current" : "replaced")): \(error) — \((error as NSError).userInfo)")
        guard current else { return }   // a stream we already replaced
        queue.async { [weak self] in self?.discardAdaptive(for: stream) }
        if CaptureAccessProbe.isRefusal(error) { onAccessRefused?() }
        if !scoped { onStopped?(error) }
    }
}
