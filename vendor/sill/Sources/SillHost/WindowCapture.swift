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
    /// The stream ended on its own (window closed, permission revoked). Called on an SCK thread.
    var onStopped: ((Error) -> Void)?
    enum ScopedLoss {
        case frameStatus(Int)
        case streamError(Int)

        var logReason: String {
            switch self {
            case .frameStatus(let status): return "capture.frameStatus.\(status)"
            case .streamError(let code): return "capture.streamError.\(code)"
            }
        }
    }

    private var scopedUnavailable: ((ScopedLoss) -> Void)?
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
               scopedUnavailable: ((ScopedLoss) -> Void)? = nil) async throws {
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
            self.waitsForFirstFrame = waitForFirstFrame
            completeFrameSeen = false
        }
        do {
            if let scopedDeadline {
                try await stream.startScopedCapture(until: scopedDeadline)
            } else {
                try await stream.startCapture()
            }
        } catch {
            stateLock.withLock {
                if self.stream === stream { self.stream = nil }
            }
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
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in queue.async { c.resume() } }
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
                scopedUnavailable?(.frameStatus(statusRaw))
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
        onFrame?(pixelBuffer, CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        let (current, scoped) = stateLock.withLock { () -> (Bool, Bool) in
            guard stream === self.stream else { return (false, false) }
            self.stream = nil
            scopedUnavailable?(.streamError((error as NSError).code))
            return (true, scopedUnavailable != nil)
        }
        print("Capture stream stopped (\(current ? "current" : "replaced")): \(error) — \((error as NSError).userInfo)")
        guard current else { return }   // a stream we already replaced
        if CaptureAccessProbe.isRefusal(error) { onAccessRefused?() }
        if !scoped { onStopped?(error) }
    }
}
