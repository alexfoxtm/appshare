import Foundation
import CoreMedia
import ScreenCaptureKit
import StreamProtocol

/// One display selection. The caller fences outgoing messages to its recipient and capture epoch.
final class IndependentMirrorCapture {
    private let capture = WindowCapture()
    private let ticket: UInt64
    private let captureFPS: Int
    private let onLost: () -> Void
    private let lock = NSLock()
    private enum State { case idle, starting, active, stopped }
    private var state = State.idle
    private var encoder: HEVCEncoder?
    private var pending: (CVPixelBuffer, CMTime)?

    init(width: Int, height: Int, fps: Int, limits: HEVCEncoder.MirrorLimits, bitrate: Int, prioritizeSpeed: Bool, software: Bool,
         send: @escaping (StreamMessage) -> Void, onLost: @escaping () -> Void,
         onAccessRefused: @escaping () -> Void, onHung: @escaping (HEVCEncoder) -> Void) throws {
        captureFPS = software ? min(fps, 60) : fps
        let rate = StreamRate.capped(captureFPS, pixels: width * height, software: software)
        let scaled = bitrate * rate / 60
        let encoder = try HEVCEncoder(width: width, height: height, fps: rate,
                                      bitrate: fps == CompactQuality.fps ? min(scaled, CompactQuality.bitrate) : scaled,
                                      prioritizeSpeed: prioritizeSpeed, software: software, mirrorLimits: limits)
        self.encoder = encoder
        self.onLost = onLost
        ticket = capture.reserveStart()
        capture.onAccessRefused = onAccessRefused
        encoder.onHung = { [weak self, weak encoder] in
            self?.lost()
            if let encoder { onHung(encoder) }
        }
        encoder.onEncoded = { [weak self] data, keyframe, sets, _ in
            guard let self, self.lock.withLock({ self.state == .active }) else { return }
            let now = Date().timeIntervalSince1970
            if let sets {
                send(StreamMessage(kind: .parameterSets, timestamp: now, isKeyframe: true, payload: sets.encoded()))
            }
            send(StreamMessage(kind: .frame, timestamp: now, isKeyframe: keyframe, payload: data))
        }
    }

    deinit { stop() }

    func start(filter: SCContentFilter, bounds: CGRect) async throws {
        let encoder = try lock.withLock {
            guard state == .idle, let encoder = self.encoder else { throw CancellationError() }
            state = .starting
            return encoder
        }
        do {
            try Task.checkCancellation()
            let stream = try await capture.start(
                filter: filter, width: encoder.width, height: encoder.height, fps: captureFPS, showsCursor: true,
                mode: .mirror, waitForFirstFrame: true,
                scopedUnavailable: { [weak self] _ in self?.lost() },
                frameHandler: { [weak self] _, pixels, pts in self?.receive(pixels, pts: pts) },
                reserved: ticket, mirrorBounds: bounds)
            // The start already waited for the first complete frame; its handler runs just after
            // that on the capture queue, so this only waits for the handoff, not for capture.
            let deadline = ContinuousClock.now + .seconds(1)
            while ContinuousClock.now < deadline {
                try Task.checkCancellation()
                guard capture.currentStream === stream else { throw CancellationError() }
                let ready = try lock.withLock {
                    guard state == .starting else { throw CancellationError() }
                    return pending != nil
                }
                if ready { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw ScopedCaptureWait.TimedOut()
        } catch {
            if CaptureAccessProbe.isRefusal(error) { capture.onAccessRefused?() }
            stop()
            throw error
        }
    }

    private func receive(_ pixels: CVPixelBuffer, pts: CMTime) {
        lock.withLock {
            switch state {
            case .starting: pending = (pixels, pts)
            case .active: encoder?.encode(pixels, pts: pts)
            case .idle, .stopped: break
            }
        }
    }

    /// An idle display may have only one frame. Submit it before admitting any later sample.
    @discardableResult
    func activate() -> Bool {
        lock.withLock {
            guard state == .starting, let (pixels, pts) = pending, let encoder else { return false }
            pending = nil
            state = .active
            encoder.encode(pixels, pts: pts, forceKeyframe: true)
            return true
        }
    }

    func setLimits(edge: Int?, fps: Int) {
        lock.withLock { state == .active ? encoder : nil }?.setMirrorLimits(maxLongEdge: edge, fps: fps)
    }

    func requestKeyframe() {
        lock.withLock {
            if state == .active { encoder?.requestKeyframe() }
        }
    }

    private func lost() {
        if retire() { onLost() }
    }

    func stop() { _ = retire() }

    private func retire() -> Bool {
        let retired = lock.withLock {
            guard state != .stopped else { return false }
            state = .stopped
            pending = nil
            encoder = nil
            return true
        }
        // WindowCapture calls scopedUnavailable under its own lock. Defer all re-entry into it.
        if retired {
            Task { [capture] in
                capture.revokeStarts()
                await capture.stop()
            }
        }
        return retired
    }
}
