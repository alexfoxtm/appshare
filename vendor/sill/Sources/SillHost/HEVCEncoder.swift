import Foundation
import QuartzCore
import VideoToolbox
import CoreMedia
import StreamProtocol

/// HEVC encoder tuned for low latency: real time, no B-frames, keyframes on demand.
///
/// Threading, by hand and deliberately:
/// - `encode()` is called on the capture queue (and `requestKeyframe()` on the network queue or the
///   main actor). It never touches VideoToolbox itself and never waits: the frame is let in, or
///   waits in a one-slot mailbox, and it returns, so ScreenCaptureKit is never blocked by the
///   encoder. A newer frame replaces an older waiting one.
/// - `encodeQueue` (serial) hands frames to VideoToolbox one after another, in the order they were
///   let in (each is queued on it under the lock that let it in), so timestamps only go forward and
///   a requested keyframe goes with the next frame in.
///   One frame is inside VT at a time: the next goes in when the last came back, and a frame that
///   finds the place taken waits in the mailbox, where a newer one replaces it (`EncoderMailbox`,
///   which keeps this bookkeeping and is checked on its own). Latency beats quality: a frame the
///   encoder has no room for waits in the mailbox, never inside VT behind another. Two inside at
///   once was measured against the hardware's slow state and dropped (CLAUDE.md, "The 33 fps
///   plateau").
/// - A watchdog on its own queue declares the session dead when a frame has been inside VT
///   `hangAfter` seconds without an output. The owner is told (`onHung`) and starts over on the
///   software encoder, and leaves it again once a re-check finds the hardware keeping up with the
///   stream (StreamCoordinator, EncoderProbe). It has fired for two different reasons:
///   - Stuck. 2026-09-22 the Mac's hardware encoder wedged system-wide for about three hours: a
///     fresh session in a fresh process never returned a single frame. With the old direct call
///     that froze the capture queue, then `stopCapture`, then every later source switch.
///   - Busy. 2026-09-24, twice: the iOS Simulator's screen recorder runs its hardware session at
///     the encoder firmware's priority 80, a real-time session like this one at 0, and the one
///     encoder engine served the recorder while this session's frame waited 1.8 s and 8.6 s. Both
///     frames came back, and fresh sessions answered at once. The kernel's AppleAVE2 log showed it
///     (CLAUDE.md, "Frozen stream").
///   A session given up on reports on its way out whether its stalled frame ever came back
///   (`deinit`): a busy encoder hands it back, a stuck one never does.
/// - The hardware's slow state (CLAUDE.md, "The 33 fps plateau"): a session fed sparse frames for
///   about a second can settle at ~29 ms a frame instead of 9–16 and stay there through any motion
///   that follows (34 fps out of 57 captured at 3024×1964). When a stream's session does
///   (`EncoderSlowState`), the stream gets a new one in place (`replacesSlowSessions`): made on a
///   queue of its own while the old one goes on, taken at the next hand-over with a forced keyframe
///   (whose parameter sets go out with it), and the old one, holding no frame by then, completed
///   first (so its last output reaches `onEncoded` before the new session's keyframe) and
///   invalidated.
///   The mailbox, its frame ids, the watchdog and the capture carry on: a new session never counts
///   against a frame's clock, and one that hangs is a hang like any other.
final class HEVCEncoder {
    let width: Int
    let height: Int
    let software: Bool
    /// A probe's session: no counters and no lines, so a re-check while streaming leaves the
    /// stats line (whose `enc.out` is the menu's encoded fps) and the log as they were.
    let quiet: Bool
    /// Increases with every encoder this process creates, so the owner can tell an encoder made
    /// before some moment from one made after it (`latestSerial` then).
    let serial: Int
    private let fps: Int
    /// Keep the uncapped target so Auto can restore it even after live link adaptation.
    private var bitrate: Int
    private let prioritizeSpeed: Bool
    struct MirrorLimits {
        let maxLongEdge: Int?
        let fps: Int
    }

    private struct Output: Equatable {
        let width: Int
        let height: Int
        let fps: Int
        let bitrateScale: Double

        func target(_ bitrate: Int) -> Int {
            min(bitrate, max(CompactQuality.bitrate, Int(Double(bitrate) * bitrateScale)))
        }
    }

    private var activeOutput: Output
    private var requestedOutput: Output
    private var replacementID: UInt64 = 0
    private var limitMirrorCadence = false
    private var nextCaptureAt: CFTimeInterval = 0
    private var deferredCaptureAt: CFTimeInterval?
    /// Only the serial encode queue transfers pixels. Capture always keeps its original buffers.
    private var transfer: VTPixelTransferSession?
    /// The session frames go into. It changes only in `submit`, on `encodeQueue`, when a new one
    /// replaces it; read there and in `deinit`.
    private var session: VTCompressionSession?
    /// The sample that admitted each frame inside VideoToolbox, so the encoded output names the
    /// geometry of exactly those pixels. Under `lock`.
    private var verifiedByID: [Int: VirtualDesktopMode.Sample] = [:]

    /// Pixels and the sample that was observed for them. They wait, go in and are re-encoded together,
    /// so a newer waiting frame never borrows an older frame's sample.
    private struct Pending {
        let pixels: CVPixelBuffer
        let pts: CMTime
        let sample: VirtualDesktopMode.Sample?
    }

    /// Called on VideoToolbox's callback thread with one access unit (length-prefixed NALs).
    var onEncoded: ((_ data: Data, _ isKeyframe: Bool, _ parameterSets: ParameterSets?, _ sample: VirtualDesktopMode.Sample?) -> Void)?
    /// The session stopped returning frames. Called once, on the watchdog's queue. The encoder is
    /// dead afterwards: it drops every further frame.
    var onHung: (() -> Void)?
    /// For a session given up on (the watchdog, or `abandon`) with a frame still inside: called on a
    /// utility queue once VideoToolbox has let go of that frame, with the seconds since it went in.
    /// Never called while the frame stays inside, which is what a stuck encoder does. Set it before
    /// the encoder is released.
    var onStalledFrameBack: ((TimeInterval) -> Void)?
    /// TEST ONLY (EncoderProbe's SILL_TEST_PROBE_HOLD): every frame waits this long on
    /// `encodeQueue` before it goes in, as in a starved encoder (tens of ms), a busy one (seconds)
    /// or a stuck one (for good).
    var testHoldEachFrame: TimeInterval = 0

    private static let serialLock = NSLock()
    private static var lastSerial = 0
    /// The serial of the newest encoder created so far.
    static var latestSerial: Int { serialLock.lock(); defer { serialLock.unlock() }; return lastSerial }

    // Guarded by `lock`.
    private let lock = NSLock()
    /// The frame inside VideoToolbox, the one waiting behind it, whether the session is dead, and
    /// what the next frame to go in carries (its timestamp, a requested keyframe).
    private var mailbox = EncoderMailbox<Pending>()
    /// Forced keyframes VideoToolbox dropped and we asked for again (bounded, see `submit`).
    /// Most recent captured frame. ScreenCaptureKit only delivers frames when the window repaints,
    /// so a client that connects while the window is static would otherwise never get a keyframe.
    private var lastFrame: Pending?
    private var lastFrameAt: CFTimeInterval = 0
    private static func applyBitrate(_ bitrate: Int, to session: VTCompressionSession?) {
        guard let session else { return }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: bitrate as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_DataRateLimits, value: [bitrate / 8, 1] as CFArray)
    }

    /// The watchdog gave up on this session (not `abandon`): its deinit says whether the frame came back.
    private var hungReported = false
    /// Watches the stream's session for the slow state; nil when it is never replaced (a quiet probe,
    /// the software encoder, or `replacesSlowSessions` off). The launch probe has one, and its one
    /// frame never meets the rule.
    private var slowState: EncoderSlowState?
    /// A new session, made and prepared, that the next frame handed over goes into.
    private var replacement: VTCompressionSession?

    private let encodeQueue = DispatchQueue(label: "sill.encode", qos: .userInteractive)
    /// The watchdog must not share `encodeQueue`: when VideoToolbox hangs, it hangs *inside*
    /// `submit` on that queue, and a timer queued behind it would never fire (seen in the self-test).
    /// A keyframe request's second look (`keyframeCheck`) runs here for the same reason.
    private let watchdogQueue = DispatchQueue(label: "sill.encode.watchdog", qos: .utility)
    private var watchdog: DispatchSourceTimer?
    static let hangAfter: CFTimeInterval = 1.5
    /// A hardware stream session that settles in the slow state is replaced (`EncoderSlowState`).
    /// Measured alone on the engine (CLAUDE.md, "The 33 fps plateau"): the resumed motion ran at
    /// 57 fps against 34 without it. False keeps each session for the stream's life.
    static let replacesSlowSessions = true
    /// `replacesSlowSessions`, unless TEST ONLY `SILL_TEST_ENCODER_RECYCLE=1` or `0` says otherwise for
    /// this process (an A/B from one binary), which it says once, when the first hardware session
    /// that is not a quiet probe's is made (in a host, the launch probe's).
    static let replacingSlowSessions: Bool = {
        guard let value = ProcessInfo.processInfo.environment["SILL_TEST_ENCODER_RECYCLE"], let n = Int(value) else {
            return replacesSlowSessions
        }
        print("TEST: a hardware stream session settled in the slow state is \(n != 0 ? "replaced" : "kept") (SILL_TEST_ENCODER_RECYCLE=\(value))")
        return n != 0
    }()

    /// What VideoToolbox said about this encoder's session: true only when the hardware encoder
    /// really took it, nil when it did not say. The requested specification is never evidence.
    private(set) var measuredHardware: Bool?

    init(width: Int, height: Int, fps: Int, bitrate: Int, prioritizeSpeed: Bool, software: Bool = false,
         quiet: Bool = false, mirrorLimits: MirrorLimits? = nil) throws {
        self.width = width
        self.height = height
        self.software = software
        self.quiet = quiet
        self.fps = fps
        let initial = Self.output(width: width, height: height, baseFPS: fps, software: software,
                                  maxLongEdge: mirrorLimits?.maxLongEdge, fps: mirrorLimits?.fps ?? 0)
        limitMirrorCadence = mirrorLimits != nil
        activeOutput = initial
        requestedOutput = activeOutput
        self.bitrate = bitrate
        self.prioritizeSpeed = prioritizeSpeed
        Self.serialLock.lock(); Self.lastSerial += 1; serial = Self.lastSerial; Self.serialLock.unlock()
        session = try Self.makeSession(width: initial.width, height: initial.height, fps: initial.fps, bitrate: initial.target(bitrate), prioritizeSpeed: prioritizeSpeed,
                                       software: software, scaled: initial.width != width || initial.height != height)
        measuredHardware = session.flatMap(Self.acceleration)
        recordAcceleration(measuredHardware, of: "\(software ? "software" : "hardware") HEVC \(initial.width)×\(initial.height)")
        if !software, !quiet, Self.replacingSlowSessions { slowState = EncoderSlowState(now: CACurrentMediaTime()) }

        let t = DispatchSource.makeTimerSource(queue: watchdogQueue)
        t.schedule(deadline: .now() + 0.5, repeating: 0.5, leeway: .milliseconds(100))
        t.setEventHandler { [weak self] in self?.checkWatchdog() }
        t.resume()
        watchdog = t
    }

    /// What VideoToolbox itself says about a session, read from the session and nothing else: a
    /// hardware request is not a promise, and VideoToolbox can quietly hand back a software one
    /// (Saffsanity/sill#278). Nil when the property cannot be read.
    static func acceleration(of session: VTCompressionSession) -> Bool? {
        // CopyProperty hands back a +1 reference; Unmanaged keeps ARC out of the raw out-parameter
        // and takeRetainedValue balances that reference (HALMicrophoneOutput reads CF properties
        // the same way).
        var value: Unmanaged<CFTypeRef>?
        let status = VTSessionCopyProperty(session, key: kVTCompressionPropertyKey_UsingHardwareAcceleratedVideoEncoder,
                                           allocator: nil, valueOut: &value)
        return EncoderIdentity.measured(value?.takeRetainedValue(), status: status).measured
    }

    /// Records the measured identity, never the requested one. A quiet probe keeps no counter and
    /// says nothing unless the answer contradicts what it was made for.
    private func recordAcceleration(_ accelerated: Bool?, of described: String) {
        if quiet {
            if accelerated == false { print("Encoder (\(described) probe): VideoToolbox made a software session") }
            return
        }
        switch accelerated {
        case true?: bump("enc.hw")
        case false?: bump("enc.sw")
        case nil: bump("enc.hwUnknown")
        }
        let uses = accelerated.map { $0 ? "the hardware encoder" : "the software encoder" } ?? "an encoder it did not name"
        print("Encoder (\(described)): VideoToolbox uses \(uses)")
    }


    /// Whether this Mac's hardware makes an HEVC session of this size: VideoToolbox asked for one that
    /// must be hardware (without that it quietly makes a software one, Saffsanity/sill#278), a few milliseconds, then
    /// let go. Asked once a size for the process's life.
    static func hardwareTakes(width: Int, height: Int) -> Bool {
        let key = "\(width)×\(height)"
        serialLock.lock(); let known = hardwareSizes[key]; serialLock.unlock()
        if let known { return known }
        var s: VTCompressionSession?
        let spec = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true] as CFDictionary
        let status = VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height),
                                                codecType: kCMVideoCodecType_HEVC, encoderSpecification: spec,
                                                imageBufferAttributes: nil, compressedDataAllocator: nil,
                                                outputCallback: nil, refcon: nil, compressionSessionOut: &s)
        let accelerated = s.flatMap(acceleration)
        if let s { VTCompressionSessionInvalidate(s) }
        let created = status == noErr && s != nil
        // Measured, not inferred from the requirement above: a session that exists may still be
        // software, and a measured software session is never counted as hardware.
        let identity = EncoderIdentity(accelerated)
        let takes = identity.takesHardware(created: created)
        switch identity {
        case .hardware: Stats.shared.bump("enc.hwTake")
        case .software: Stats.shared.bump("enc.swTake")
        case .unknown: if takes { Stats.shared.bump("enc.hwTakeUnknown") }
        }
        if created, identity == .software {
            print("Encoder: VideoToolbox made a software HEVC session for \(key) although hardware was required")
        }
        serialLock.lock(); hardwareSizes[key] = takes; serialLock.unlock()
        return takes
    }
    private static var hardwareSizes: [String: Bool] = [:]   // under serialLock

    /// A session with this encoder's settings, ready for its first frame: the stream's first, and
    /// each one that replaces a session settled in the slow state.
    private static func makeSession(width: Int, height: Int, fps: Int, bitrate: Int, prioritizeSpeed: Bool,
                                    software: Bool, scaled: Bool = false) throws -> VTCompressionSession {
        var s: VTCompressionSession?
        var spec: [CFString: Any] = [:]
        if software { spec[kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder] = false }
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ]
        let status = VTCompressionSessionCreate(
            allocator: nil, width: Int32(width), height: Int32(height),
            codecType: kCMVideoCodecType_HEVC, encoderSpecification: spec.isEmpty ? nil : spec as CFDictionary,
            imageBufferAttributes: scaled ? attributes as CFDictionary : nil, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &s)
        guard status == noErr, let session = s else { throw EncoderError.create(status) }

        func set(_ key: CFString, _ value: CFTypeRef) { VTSessionSetProperty(session, key: key, value: value) }
        set(kVTCompressionPropertyKey_RealTime, kCFBooleanTrue)
        set(kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_HEVC_Main_AutoLevel)
        set(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse)      // no B-frames
        // Keyframes are requested on demand (new client, dropped delta, source switch); this is
        // only a safety interval. Longer intervals cut the periodic IDR hitch; 4 s is the value
        // every working stream so far has used.
        // The away ladder's trials time their pulses around this cadence (AwayVideoQuality.keyframeInterval).
        set(kVTCompressionPropertyKey_MaxKeyFrameInterval, AwayVideoQuality.keyframeIntervalFrames(fps: fps) as CFNumber)
        set(kVTCompressionPropertyKey_ExpectedFrameRate, fps as CFNumber)
        set(kVTCompressionPropertyKey_AverageBitRate, bitrate as CFNumber)
        set(kVTCompressionPropertyKey_DataRateLimits, [bitrate / 8, 1] as CFArray)
        if prioritizeSpeed || software, #available(macOS 14.0, *) {
            set(kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, kCFBooleanTrue)
        }
        VTCompressionSessionPrepareToEncodeFrames(session)
        return session
    }

    private static func output(width: Int, height: Int, baseFPS: Int, software: Bool,
                               maxLongEdge: Int?, fps: Int) -> Output {
        let edge = max(width, height)
        let limit = maxLongEdge.flatMap { $0 > 0 ? min($0, edge) : nil } ?? edge
        func dimension(_ value: Int) -> Int {
            guard limit < edge else { return value }
            return max(2, (value * limit / edge) & ~1)
        }
        let w = dimension(width), h = dimension(height)
        // The full display may only fit at 30 fps, while its 1080p output fits at 60.
        let rate = fps > 0 ? StreamRate.capped(fps, pixels: w * h, software: software) : baseFPS
        let scale = Double(w * h) / Double(width * height) * Double(rate) / Double(baseFPS)
        return Output(width: w, height: h, fps: rate, bitrateScale: scale)
    }

    /// A viewer's limits only change this encoder. ScreenCaptureKit and the picture grant stay live.
    func setMirrorLimits(maxLongEdge: Int?, fps: Int) {
        let output = Self.output(width: width, height: height, baseFPS: self.fps, software: software,
                                 maxLongEdge: maxLongEdge, fps: fps)
        encodeQueue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.limitMirrorCadence = true
            guard !self.mailbox.dead, self.requestedOutput != output else { self.lock.unlock(); return }
            self.requestedOutput = output
            let spare = self.replacement
            self.replacement = nil
            self.lock.unlock()
            if let spare { Self.retire(spare) }
            self.makeReplacement()
        }
    }

    /// Adjusts the live session's target bitrate, best effort, without restarting capture: link
    /// adaptation's frequent, small steps (5G / Tailscale congestion). VideoToolbox takes
    /// AverageBitRate and DataRateLimits, but the hardware encoder's rate control was measured not
    /// to follow a live change (2026-09-25, M2 Pro; StreamCoordinator.restartNeeded records it), so
    /// a change the viewer picked goes through `retargetBitrate`, which starts a fresh session.
    func updateBitrate(_ newBitrate: Int) {
        let clamped = min(max(newBitrate, CompactQuality.bitrate), QualityLimits.maxEncoderBitrate)
        encodeQueue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            guard clamped != self.bitrate else { self.lock.unlock(); return }
            self.bitrate = clamped
            let spare = self.replacement
            let current = self.activeOutput.target(clamped)
            let requested = self.requestedOutput.target(clamped)
            self.lock.unlock()
            Self.applyBitrate(current, to: self.session)
            Self.applyBitrate(requested, to: spare)
        }
    }

    /// A viewer's quality pick: the stream's new target, taken by a fresh session at that rate
    /// (`makeReplacement`), which the next frame swaps in with a forced keyframe. The capture and
    /// the viewer never stop, and the hardware encoder's rate control starts at the new target
    /// instead of being asked to follow one (which it was measured not to do, `updateBitrate`).
    /// A software session follows a live change, so it is set in place; a spare already waiting
    /// gets the target before its first frame.
    func retargetBitrate(_ newBitrate: Int) {
        let clamped = min(max(newBitrate, CompactQuality.bitrate), QualityLimits.maxEncoderBitrate)
        encodeQueue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let unchanged = clamped == self.bitrate
            self.bitrate = clamped
            let spare = self.replacement
            let current = self.activeOutput.target(clamped)
            let requested = self.requestedOutput.target(clamped)
            self.lock.unlock()
            guard !unchanged else { return }
            if let spare {
                Self.applyBitrate(requested, to: spare)
            } else if self.software {
                Self.applyBitrate(current, to: self.session)
            } else {
                self.makeReplacement()
            }
        }
    }

    /// The watchdog gave up on this session. The owner checks this after installing an encoder,
    /// because a hang report that arrived mid-switch was ignored (see StreamCoordinator).
    var isDead: Bool { lock.lock(); defer { lock.unlock() }; return mailbox.dead }

    /// Give up on this session quietly: no watchdog report, no `enc.hung`. A probe calls this when
    /// its frame has not come back in time, since the owner already knows. True when that frame
    /// is still inside VideoToolbox (then `onStalledFrameBack` tells when it comes out); false
    /// when it came back just now.
    @discardableResult
    func abandon() -> Bool {
        lock.lock(); let inside = mailbox.giveUp(); lastFrame = nil; let spare = replacement; replacement = nil; lock.unlock()
        watchdog?.cancel()
        if let spare { Self.retire(spare) }
        return inside
    }

    deinit {
        watchdog?.cancel()
        if let spare = replacement { Self.retire(spare) }   // made for the slow state, never used
        guard let session else { return }
        lock.lock()
        // Drain a live session with a frame let in. One given up on with a frame inside VideoToolbox
        // (the watchdog, or a probe's `abandon`) is stalled: a dead session never clears it, and
        // `since` is when that frame went in.
        let teardown = mailbox.teardown
        let report = hungReported && !quiet
        lock.unlock()
        let described = "\(software ? "software" : "hardware") HEVC \(width)×\(height)"
        let back = onStalledFrameBack
        // Never tear a live session down with a frame still inside the hardware encoder. The system
        // log for 2026-09-22 shows every wedge began with a session whose first frame never came
        // back after the session was invalidated under it (the encoder service then logs "Frame
        // POC 0 timed out" every 4 s for good, and two such orphans stalled the hardware for every
        // later session until a reboot). Draining first costs up to a frame's time on a healthy
        // session (a few ms; about 29 ms in the hardware's slow state). A dead session is not
        // drained: that call would never return if the encoder is stuck. Invalidating it can itself
        // block, so none of this runs on the caller's thread.
        //
        // The invalidate waits for a frame still inside (measured 2026-09-25: 17 ms for a 3024×1898
        // frame in flight, whose output handler ran just before it returned; 2026-09-24 the encoder
        // service's own invalidate waited 0.17 s and 7.06 s for the stalled frames, which then
        // completed). So its return is when a stalled frame came back: a busy encoder, not a stuck
        // one, which never lets go and leaves this thread blocked for good.
        DispatchQueue.global(qos: .utility).async {
            if teardown == .drain { VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid) }
            VTCompressionSessionInvalidate(session)
            guard case .stalled(let since) = teardown else { return }
            let seconds = CACurrentMediaTime() - since
            if report {
                print("Encoder (\(described)): the stalled frame came back after \(String(format: "%.1f", seconds)) s; the encoder was busy, not stuck.")
            }
            back?(seconds)
        }
    }

    /// A window with no repaint for this long is still: a keyframe asked for then re-encodes the
    /// last frame, since no captured frame is coming to carry it.
    static let stillAfter: CFTimeInterval = 0.05

    /// Next frame becomes a keyframe (client connected, a delta was dropped, source switched).
    /// While frames are flowing the next captured frame simply carries the flag. When the window is
    /// still (no repaint in the last `stillAfter`) the last frame is re-encoded at once. A request
    /// that comes within `stillAfter` of a repaint is looked at again just after that much time has
    /// passed since the repaint (`keyframeCheck`): the window may have stopped then, and nothing
    /// would carry the flag until it repaints (a device joining, or one whose delta was dropped,
    /// waited with a black or stale picture). The flag, the decision and the re-encode's admission
    /// are one hold of the lock: a repaint that lands meanwhile goes in after the re-encode, never
    /// before it (the older picture would then go into VideoToolbox last and stay on the device
    /// until the next repaint, and `lastFrame` fall back to it).
    func requestKeyframe() {
        requestKeyframe(retrying: nil)
    }

    private func requestKeyframe(retrying recoveryGeneration: UInt64?) {
        lock.lock()
        guard mailbox.requestKeyframe(retrying: recoveryGeneration) else {
            lock.unlock()
            return
        }
        let now = CACurrentMediaTime()
        var admission: Admission?
        var lookAgainIn: CFTimeInterval?
        if now - lastFrameAt >= Self.stillAfter {
            if let last = lastFrame {
                admission = admitLocked(last.pixels, pts: reencodePTS(), sample: last.sample, fromCapture: false, now: now)
            }
        } else {
            lookAgainIn = lastFrameAt + Self.stillAfter + 0.01 - now
        }
        lock.unlock()
        if let admission { count(admission) }
        // The watchdog's queue: never blocked by VideoToolbox, and this takes the lock only briefly.
        if let lookAgainIn { watchdogQueue.asyncAfter(deadline: .now() + lookAgainIn) { [weak self] in self?.keyframeCheck() } }
    }

    /// watchdogQueue, a little over `stillAfter` after the repaint a keyframe request came right
    /// after: the last frame is re-encoded if the flag is still set, no frame is on its way to
    /// VideoToolbox to carry it (on `encodeQueue`, or waiting in the mailbox), and the window has
    /// not repainted since. A repaint since either carried the flag or came before a later request,
    /// which then looks again itself.
    private func keyframeCheck() {
        lock.lock()
        let now = CACurrentMediaTime()
        var admission: Admission?
        if mailbox.keyframeRequested, !mailbox.dead, !mailbox.frameOnItsWay, now - lastFrameAt >= Self.stillAfter,
           let last = lastFrame {
            admission = admitLocked(last.pixels, pts: reencodePTS(), sample: last.sample, fromCapture: false, now: now)
        }
        lock.unlock()
        if let admission { count(admission) }
    }

    /// Capture queue. Returns at once.
    func encode(_ pixelBuffer: CVPixelBuffer, pts: CMTime, forceKeyframe: Bool = false, sample: VirtualDesktopMode.Sample? = nil) {
        lock.lock()
        let now = CACurrentMediaTime()
        if limitMirrorCadence, !mailbox.dead, !forceKeyframe, !mailbox.keyframeRequested, now < nextCaptureAt {
            // Keep the newest repaint, including the final one if the display becomes still.
            lastFrame = Pending(pixels: pixelBuffer, pts: pts, sample: sample)
            lastFrameAt = now
            if deferredCaptureAt == nil {
                let deadline = nextCaptureAt
                deferredCaptureAt = deadline
                encodeQueue.asyncAfter(deadline: .now() + (deadline - now)) { [weak self] in
                    self?.flushCapture(at: deadline)
                }
            }
            lock.unlock()
            return
        }
        if !mailbox.dead { slowState?.captured(at: now) }
        let admission = admitLocked(pixelBuffer, pts: pts, sample: sample, fromCapture: true, now: now, forceKeyframe: forceKeyframe)
        lock.unlock()
        count(admission)
    }

    private func flushCapture(at deadline: CFTimeInterval) {
        lock.lock()
        guard deferredCaptureAt == deadline, !mailbox.dead, let frame = lastFrame else { lock.unlock(); return }
        let now = CACurrentMediaTime()
        slowState?.captured(at: now)
        let admission = admitLocked(frame.pixels, pts: frame.pts, sample: frame.sample, fromCapture: false, now: now)
        lock.unlock()
        count(admission)
    }

    private typealias Admission = EncoderMailbox<Pending>.Admission

    /// Under `lock`: a new frame goes in, waits in the mailbox, or is dropped. A frame let in is
    /// queued on `encodeQueue` before the lock is released, so the queue's order is the order the
    /// frames were let in, whichever thread let each in (the capture queue, the network queue, the
    /// main actor, VideoToolbox's callback thread): `async` never waits, and the capture queue
    /// still never waits on VideoToolbox.
    private func admitLocked(_ pixelBuffer: CVPixelBuffer, pts: CMTime, sample: VirtualDesktopMode.Sample?,
                             fromCapture: Bool, now: CFTimeInterval, forceKeyframe: Bool = false) -> Admission {
        let frame = Pending(pixels: pixelBuffer, pts: pts, sample: sample)
        let admission = mailbox.admit(frame, now: now, forceKeyframe: forceKeyframe)
        if admission != .dropped {
            deferredCaptureAt = nil
            if limitMirrorCadence {
                // Follow the original cadence across small timer delays, never catch up after a pause.
                let interval = 1 / Double(activeOutput.fps)
                let onTime = (0..<interval).contains(now - nextCaptureAt)
                nextCaptureAt = (onTime ? nextCaptureAt : now) + interval
            }
            // The last frame keeps its own sample: a still re-encode names the pixels it encodes.
            lastFrame = frame
            // A re-encode of the last frame is not a repaint: it must not make the window look live
            // to the next requestKeyframe, or a retry after a dropped keyframe would do nothing.
            if fromCapture { lastFrameAt = now }
        }
        if case .goesIn(let id) = admission {
            if let sample { verifiedByID[id] = sample }
            encodeQueue.async { [weak self] in self?.submit(pixelBuffer, pts: pts, id: id) }
        }
        return admission
    }

    /// Under `lock`: a re-encode of the last frame is stamped just after the last timestamp handed
    /// to VideoToolbox (`EncoderMailbox.handOver` still moves it past any frame let in before it).
    private func reencodePTS() -> CMTime {
        let lastPTS = mailbox.lastPTS
        return lastPTS.isValid ? CMTimeAdd(lastPTS, CMTime(value: 1, timescale: 1000)) : CMClockGetTime(CMClockGetHostTimeClock())
    }

    /// The counters for an admission, once the lock is released.
    private func count(_ admission: Admission) {
        switch admission {
        case .goesIn: break
        case .waits(let replaced): if replaced { bump("enc.mailboxDrop") }   // newer frame wins
        case .dropped: bump("enc.deadDrop")
        }
    }

    /// encodeQueue: frames go into VideoToolbox one after another, in the order they were let in,
    /// one inside at a time (`EncoderMailbox`).
    private func submit(_ pixelBuffer: CVPixelBuffer, pts requested: CMTime, id: Int) {
        guard var session else { return }
        lock.lock()
        let now = CACurrentMediaTime()
        let handOver = mailbox.handOver(id, pts: requested, now: now)
        // A new session is waiting (the slow state): this frame goes into it. The old one holds no
        // frame now, since this one was let in only once the last came back.
        var retired: VTCompressionSession?
        if handOver != nil, let next = replacement {
            replacement = nil
            retired = session
            session = next
            self.session = next
            activeOutput = requestedOutput
            if limitMirrorCadence { nextCaptureAt = now + 1 / Double(activeOutput.fps) }
            mailbox.noteSessionSwapped()
            slowState?.swapped(at: now)
        }
        let needsUsableKeyframe = mailbox.needsUsableKeyframe
        let sessionGeneration = mailbox.sessionGeneration
        let recoveryGeneration = mailbox.keyframeRecoveryGeneration(for: id)
        let output = activeOutput
        lock.unlock()
        guard let handOver else { return }   // a frame queued just before the watchdog gave up
        if retired != nil {
            // A replacement session is a created session too: measure it, never assume it is hardware.
            let accelerated = Self.acceleration(of: session)
            measuredHardware = accelerated
            recordAcceleration(accelerated, of: "\(software ? "software" : "hardware") HEVC \(output.width)×\(output.height), replacement")
        }
        if let retired {
            // The old session's last output may not have reached `onEncoded` yet: its handler let
            // this frame in (`frameReturned`) before handing its own frame on (`onEncoded`), and the new
            // session calls back on a thread of its own. Should that handler be descheduled for longer
            // than the new keyframe takes (22–30 ms at 3024×1964), the device would get the old
            // delta after the keyframe that flushed its references, and show nothing new until the
            // next keyframe (up to 4 s). Completing the old session first waits for that handler to
            // return (it holds no frame: measured on this Mac's hardware, 0.07–0.13 ms after the
            // handler ends). Never under `lock`, which the handler takes. Were this ever to block
            // for good, this frame's clock, started at its hand-over, still fires the watchdog.
            VTCompressionSessionCompleteFrames(retired, untilPresentationTimeStamp: .invalid)
            Self.retire(retired)
        }
        if handOver.ptsFixed { bump("enc.ptsFixed") }
        // Force a keyframe whenever requested, swapped, or still awaiting a usable initial IDR
        // (ForceKeyFrame is a hint, so keep retrying until a sync sample + parameter sets + payload land).
        let forced = EncoderMailbox<Pending>.forcesKeyframe(
            requested: handOver.keyframe, swappedSession: retired != nil, needsUsableKeyframe: needsUsableKeyframe)
        let props: CFDictionary? = forced ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        let pts = handOver.pts

        if testHoldEachFrame > 0 { Thread.sleep(forTimeInterval: testHoldEachFrame) }
        if id == TestHang.frame, !quiet, !software, TestHang.take() {
            // TEST ONLY (SILL_TEST_ENCODER_HANG): this frame waits here, then goes in late and comes
            // back, as frames did in a busy engine on 2026-09-24. The watchdog fires meanwhile.
            print("TEST: holding frame \(id) of the hardware HEVC \(width)×\(height) session for \(Int(TestHang.hold)) s before it goes in (SILL_TEST_ENCODER_HANG)")
            Thread.sleep(forTimeInterval: TestHang.hold)
        }
        let pixels: CVPixelBuffer
        if output.width != width || output.height != height {
            guard let scaled = downscale(pixelBuffer, for: session) else {
                if frameReturned(id, bytes: nil).forward {
                    bump("enc.scaleError")
                    if forced, let recoveryGeneration { requestKeyframe(retrying: recoveryGeneration) }
                }
                return
            }
            pixels = scaled
        } else {
            pixels = pixelBuffer
        }
        let status = VTCompressionSessionEncodeFrame(session, imageBuffer: pixels, presentationTimeStamp: pts,
                                                     duration: .invalid, frameProperties: props, infoFlagsOut: nil) { [weak self] status, _, sampleBuffer in
            guard let self else { return }
            // A session the watchdog gave up on may still cough up late output. Its clients have
            // moved on to a new session (new size, new parameter sets): never forward it.
            let returnedAt = CACurrentMediaTime()
            let sample = status == noErr ? sampleBuffer : nil
            let bytes = sample.map { CMSampleBufferGetTotalSampleSize($0) }
            // Validate and copy the first usable keyframe before admitting a successor.
            // Ordinary frames still free their slot before copying the payload.
            let initialOutput = needsUsableKeyframe ? sample.flatMap(Self.extractOutput) : nil
            let usableKeyframeGeneration = initialOutput?.isUsableKeyframe == true ? sessionGeneration : nil
            let completion = self.frameReturned(id, bytes: bytes, returnedAt: returnedAt,
                                                usableKeyframeGeneration: usableKeyframeGeneration,
                                                recoveryGeneration: recoveryGeneration)
            guard completion.forward else { return }
            guard let sample else {
                self.bump("enc.error")
                // VideoToolbox dropped the frame (real-time mode over its data-rate cap). A forced
                // keyframe must not go with it: on a static window nothing would ask again and a
                // client waiting for a keyframe would wait for good.
                if forced, let recoveryGeneration { self.requestKeyframe(retrying: recoveryGeneration) }
                return
            }
            self.bump("enc.out")
            let output = needsUsableKeyframe ? initialOutput : Self.extractOutput(from: sample)
            var deliveredUsableKeyframe = completion.usableKeyframe
            if let output {
                if !needsUsableKeyframe, output.isUsableKeyframe {
                    self.lock.lock()
                    deliveredUsableKeyframe = self.mailbox.noteEncodedOutput(
                        isKeyframe: true, hasParameterSets: true, deliveredPayload: true, sessionGeneration: sessionGeneration)
                    if deliveredUsableKeyframe, let recoveryGeneration {
                        self.mailbox.noteKeyframeDelivered(recoveryGeneration: recoveryGeneration)
                    }
                    self.lock.unlock()
                }
                self.onEncoded?(output.data, output.isKeyframe, output.parameterSets, completion.sample)
            }
            if forced, !deliveredUsableKeyframe, let recoveryGeneration {
                self.requestKeyframe(retrying: recoveryGeneration)
            }
        }
        if status != noErr {
            // Refused outright; the handler may never run. Free the slot ourselves, or the watchdog
            // would call a transient error a hang and drop the stream to the software encoder.
            if frameReturned(id, bytes: nil).forward {
                bump("enc.refused")
                if forced, let recoveryGeneration { requestKeyframe(retrying: recoveryGeneration) }
            }
        }
    }

    private func downscale(_ source: CVPixelBuffer, for session: VTCompressionSession) -> CVPixelBuffer? {
        if transfer == nil {
            guard VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &transfer) == noErr else { return nil }
        }
        var destination: CVPixelBuffer?
        guard let transfer, let pool = VTCompressionSessionGetPixelBufferPool(session),
              CVPixelBufferPoolCreatePixelBuffer(nil, pool, &destination) == kCVReturnSuccess,
              let destination,
              VTPixelTransferSessionTransferImage(transfer, from: source, to: destination) == noErr else { return nil }
        return destination
    }

    /// VT callback thread (or `submit` on a refusal): the frame's place is free; the waiting frame,
    /// if there is one, takes it. A dead session or duplicate output cannot publish a picture.
    /// `bytes`: it came back encoded, this long (nil: refused or dropped).
    @discardableResult
    private func frameReturned(_ id: Int, bytes: Int?, returnedAt: CFTimeInterval = CACurrentMediaTime(),
                               usableKeyframeGeneration: UInt64? = nil,
                               recoveryGeneration: UInt64? = nil) -> (forward: Bool, usableKeyframe: Bool, sample: VirtualDesktopMode.Sample?) {
        lock.lock()
        let now = CACurrentMediaTime()
        // The slow state is judged on frames that came back encoded, timed from their hand-over.
        var event: EncoderSlowState.Event?
        if let bytes, !mailbox.dead, let inside = mailbox.inside, inside.id == id, inside.handed {
            event = slowState?.returned(turnaround: returnedAt - inside.since, bytes: bytes, at: returnedAt)
        }
        let wasPending = mailbox.needsUsableKeyframe
        let outcome = mailbox.returned(id, now: now, usableKeyframeGeneration: usableKeyframeGeneration)
        let usableKeyframe = wasPending && !mailbox.needsUsableKeyframe
        if usableKeyframe, let recoveryGeneration { mailbox.noteKeyframeDelivered(recoveryGeneration: recoveryGeneration) }
        let sample = verifiedByID.removeValue(forKey: id)
        // Queued before the lock is released, like every frame let in (`admitLocked`).
        // The waiting frame goes in with the sample that was observed for its own pixels.
        if case .next(let frame, let next) = outcome {
            if let waiting = frame.sample { verifiedByID[next] = waiting }
            encodeQueue.async { [weak self] in self?.submit(frame.pixels, pts: frame.pts, id: next) }
        }
        lock.unlock()
        if let event { slowStateSays(event) }
        switch outcome {
        case .late, .duplicate: return (false, false, nil)
        case .freed, .next: return (true, usableKeyframe, sample)
        }
    }

    /// watchdogQueue, every 0.5 s. `encodeQueue` may be blocked inside VideoToolbox for good at this
    /// point; that thread is abandoned with the session.
    private func checkWatchdog() {
        lock.lock()
        let hung = mailbox.giveUpIfHung(now: CACurrentMediaTime(), after: Self.hangAfter)
        var spare: VTCompressionSession?
        if hung { hungReported = true; lastFrame = nil; spare = replacement; replacement = nil }   // lastFrame: 8+ MB at Retina size, no longer needed
        lock.unlock()
        guard hung else { return }
        if let spare { Self.retire(spare) }
        watchdog?.cancel()
        bump("enc.hung")
        if !quiet {
            print("Encoder (\(software ? "software" : "hardware") HEVC \(width)×\(height)) returned nothing for \(Int(Self.hangAfter * 1000)) ms: giving up on this session")
        }
        onHung?()
    }

    /// What the slow-state watch asks for, outside the lock: a new session, or the one line saying
    /// how the last one went.
    private func slowStateSays(_ event: EncoderSlowState.Event) {
        switch event {
        case .replace: makeReplacement()
        case .judged(let report): print(Self.describe(report, session: "hardware HEVC \(width)×\(height)"))
        case .relapsed(let slow, let count):
            print("Encoder (hardware HEVC \(width)×\(height)): frames took \(Int((slow.turnaround * 1000).rounded())) ms each again; "
                  + "the last \(count) new sessions each went slow within \(Int(EncoderSlowState.relapseWithin)) s, so this stream keeps this one and gets no other.")
        }
    }

    /// A new session with the stream's settings, made on a queue of its own while the old one goes
    /// on (making one takes tens of ms, which must count against no frame's clock); `submit` hands
    /// the next frame to it. One that cannot be made leaves the stream on the old one.
    private func makeReplacement() {
        lock.lock()
        let output = requestedOutput
        let bitrate = output.target(self.bitrate)
        replacementID &+= 1
        let id = replacementID
        lock.unlock()
        let scaled = output.width != width || output.height != height
        let speed = prioritizeSpeed, software = self.software
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let made = try? HEVCEncoder.makeSession(width: output.width, height: output.height, fps: output.fps,
                                                   bitrate: bitrate, prioritizeSpeed: speed, software: software, scaled: scaled)
            guard let self else { if let made { HEVCEncoder.retire(made) }; return }
            self.encodeQueue.async { [weak self] in
                guard let self else { if let made { HEVCEncoder.retire(made) }; return }
                self.lock.lock()
                guard self.replacementID == id, !self.mailbox.dead else {
                    self.lock.unlock()
                    if let made { HEVCEncoder.retire(made) }
                    return
                }
                let current = output.target(self.bitrate)
                let taken = made != nil
                let displaced = taken ? self.replacement : nil
                if taken {
                    self.replacement = made
                    // An idle display may never repaint. Give the new session the latest original
                    // pixels, unless a hand-over is already queued to perform the swap.
                    if output != self.activeOutput, !self.mailbox.frameOnItsWay, let last = self.lastFrame {
                        _ = self.admitLocked(last.pixels, pts: self.reencodePTS(), sample: last.sample,
                                             fromCapture: false, now: CACurrentMediaTime())
                    }
                } else {
                    self.requestedOutput = self.activeOutput
                    self.slowState?.replacementFailed(at: CACurrentMediaTime())
                }
                self.lock.unlock()
                if current != bitrate { Self.applyBitrate(current, to: made) }
                if let displaced { HEVCEncoder.retire(displaced) }
            }
        }
    }

    /// A session holding no frame, invalidated off the caller's queue (the call can block).
    private static func retire(_ session: VTCompressionSession) {
        DispatchQueue.global(qos: .utility).async {
            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(session)
        }
    }

    /// The line a new session's verdict prints, once per new session.
    static func describe(_ r: EncoderSlowState.Report, session: String) -> String {
        func ms(_ t: CFTimeInterval) -> String { "\(Int((t * 1000).rounded())) ms" }
        let size = r.keyframeBytes >= 1_000_000 ? String(format: "%.1f MB", Double(r.keyframeBytes) / 1_000_000)
                                                : "\(Int((Double(r.keyframeBytes) / 1000).rounded())) kB"
        let before = "Encoder (\(session)): frames took \(ms(r.slow.turnaround)) each (\(Int(r.slow.outputFPS.rounded())) fps out of \(Int(r.slow.inputFPS.rounded())) captured)"
        let cost = "a \(size) keyframe, \(ms(r.gap)) between frames"
        guard let t = r.turnaround else {
            return "\(before); a new session took over (\(cost)), and the picture went still before it could be timed."
        }
        if r.noFaster {
            return "\(before); a new session takes \(ms(t)), no faster, so this stream keeps it and gets no other (\(cost))."
        }
        return "\(before); a new session takes \(ms(t)) (\(cost))."
    }

    /// Every counter this encoder keeps goes through here: a quiet one (a probe) keeps none.
    private func bump(_ key: String) {
        if !quiet { Stats.shared.bump(key) }
    }

    private struct EncodedOutput {
        let data: Data
        let isKeyframe: Bool
        let parameterSets: ParameterSets?

        var isUsableKeyframe: Bool { isKeyframe && parameterSets != nil }
    }

    private static func extractOutput(from sb: CMSampleBuffer) -> EncodedOutput? {
        var isKey = true
        if let arr = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[CFString: Any]],
           let first = arr.first, let notSync = first[kCMSampleAttachmentKey_NotSync] as? Bool {
            isKey = !notSync
        }
        var ps: ParameterSets?
        if isKey, let desc = CMSampleBufferGetFormatDescription(sb) {
            ps = Self.parameterSets(from: desc)
        }
        guard let block = CMSampleBufferGetDataBuffer(sb) else { return nil }
        let length = CMBlockBufferGetDataLength(block)
        guard length > 0 else { return nil }
        var data = Data(count: length)
        let copied = data.withUnsafeMutableBytes { raw -> OSStatus in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: raw.baseAddress!)
        }
        guard copied == noErr else { return nil }
        return EncodedOutput(data: data, isKeyframe: isKey, parameterSets: ps)
    }

    static func parameterSets(from desc: CMFormatDescription) -> ParameterSets? {
        var count = 0
        var nalLen: Int32 = 0
        guard CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(desc, parameterSetIndex: 0, parameterSetPointerOut: nil,
                                                                 parameterSetSizeOut: nil, parameterSetCountOut: &count,
                                                                 nalUnitHeaderLengthOut: &nalLen) == noErr,
              count > 0, nalLen > 0 else { return nil }
        var sets: [Data] = []
        for i in 0..<count {
            var ptr: UnsafePointer<UInt8>?
            var size = 0
            guard CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(desc, parameterSetIndex: i, parameterSetPointerOut: &ptr,
                                                                     parameterSetSizeOut: &size, parameterSetCountOut: nil,
                                                                     nalUnitHeaderLengthOut: nil) == noErr,
                  let ptr, size > 0 else { return nil }
            sets.append(Data(bytes: ptr, count: size))
        }
        return ParameterSets(nalUnitHeaderLength: Int(nalLen), sets: sets)
    }

    enum EncoderError: Error { case create(OSStatus) }

    /// TEST ONLY. `SILL_TEST_ENCODER_HANG=N`: the first N hardware stream sessions of this process
    /// each hold their 90th frame on `encodeQueue` for 3 s before handing it to VideoToolbox (later
    /// frames wait in the mailbox), so the watchdog fires 1.5 s after it went in, the owner falls
    /// back to the software encoder, and the frame then goes in and comes back late, as in a busy
    /// engine (2026-09-24). N = 2 makes the return to the hardware hang once more, for the
    /// re-check's backoff. Probes (quiet) never take one. Read once; nothing else changes without
    /// the variable.
    private enum TestHang {
        static let frame = 90
        static let hold: TimeInterval = 3
        private static let lock = NSLock()
        private static var left = Int(ProcessInfo.processInfo.environment["SILL_TEST_ENCODER_HANG"] ?? "") ?? 0
        static func take() -> Bool {
            lock.lock(); defer { lock.unlock() }
            guard left > 0 else { return false }
            left -= 1
            return true
        }
    }
}
