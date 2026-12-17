import CoreGraphics
import Foundation
import StreamProtocol

/// What a quality change does to a running stream: the field the live encoder takes without
/// stopping the picture, and the ones that need the pipeline started again.
///
/// Live is the bitrate alone: a fresh VideoToolbox session at the new target is swapped in by the
/// next frame (`HEVCEncoder.retargetBitrate`), with a forced keyframe, so the capture and the
/// viewer keep running (a live session's AverageBitRate was measured not to be followed by the
/// hardware encoder, 2026-09-25; StreamCoordinator.restartNeeded records it). A rate is not:
/// ScreenCaptureKit's `minimumFrameInterval` can only be changed through `SCStream.updateConfiguration`,
/// and that wedged capture on macOS 27 (frames stopped, the next `stopCapture` never returned:
/// WindowCapture.swift's `showsCursor` note and the cursor note in StreamCoordinator.swift record
/// it, and the adaptive gate deliberately never calls it), so the project's rule is never to call
/// it on a running stream: not per frame, not per viewport, and not per quality change. The size
/// is not live either: a VideoToolbox session is made for one width×height and cannot change it,
/// and every proof a stream carries (a mirror's fence, a verified surface's sample, an exact
/// stage's token) is bound to the size it started with. Both restart once, and the device's
/// connection is kept.
///
/// Pure: CoreGraphics and Foundation, checked with the host's settings check
/// (Tests/checks/away-quality).
enum LiveQuality {
    /// The running pipeline, as `select` started it.
    struct Running: Equatable {
        /// The rate the devices are told (`StreamCoordinator.fps`).
        var fps: Int
        /// The rate the capture and encoder run (`pipelineFPS`: `StreamRate` may hold it below `fps`).
        var pipelineFPS: Int
        /// The running quality pair's bitrate, per 60 fps.
        var bitrate: Int
        /// The scale the capture runs at, the software encoder's 1 included.
        var captureScale: CGFloat
        var prioritizeSpeed: Bool
        var virtualDisplay: Bool
        /// The source is a window: only then does the virtual display belong to the pipeline.
        var window: Bool
    }

    /// What the settings now say the pipeline should be.
    struct Next: Equatable {
        var fps: Int
        var pipelineFPS: Int
        var bitrate: Int
        var captureScale: CGFloat
        var prioritizeSpeed: Bool
        var virtualDisplay: Bool
    }

    /// The live part of the change, and whether the pipeline must start again.
    struct Plan: Equatable {
        /// The encoder's target, bits a second.
        var encoderBitrate: Int?
        /// The pipeline must start again (the rate, the size, the encoder's speed, the display).
        var restarts: Bool = false

        /// Nothing to do: the running pipeline already matches.
        var isEmpty: Bool { encoderBitrate == nil && !restarts }
        /// The running encoder can take it.
        var isLive: Bool { !restarts && encoderBitrate != nil }
    }

    static func plan(running: Running, next: Next) -> Plan {
        // The rate restarts (see above); so do the size, the encoder's speed and a window's display,
        // knobs of the session itself which only a start applies.
        guard next.fps == running.fps, next.pipelineFPS == running.pipelineFPS,
              next.captureScale == running.captureScale,
              next.prioritizeSpeed == running.prioritizeSpeed,
              next.virtualDisplay == running.virtualDisplay || !running.window else {
            return Plan(restarts: true)
        }
        // The bitrate knob is per 60 fps: the target is the knob at the running rate.
        let wasBitrate = QualityLimits.encoderTarget(bitrate: running.bitrate, fps: running.pipelineFPS)
        let newBitrate = QualityLimits.encoderTarget(bitrate: next.bitrate, fps: next.pipelineFPS)
        return Plan(encoderBitrate: newBitrate != wasBitrate ? newBitrate : nil)
    }
}

// A scoped share's quality, the pure parts: its target's scale as the capture really runs it,
// whether a pick is the same picture as what runs, and whether a settings change moved a quality
// knob at all.
extension LiveQuality {
    /// The scale a share's picture really runs at: a target's knob held to the display's own scale
    /// (`CaptureScale.effective`'s rule, kept here so the check compiles it without ScreenCaptureKit).
    static func effectiveScale(_ scale: Double, displayScale: Double?) -> Double {
        guard let d = displayScale, d.isFinite, d > 0 else { return scale }
        return min(scale, d)
    }

    /// Whether a pick is the same rate and size as what the share runs, so only its bitrate goes to
    /// the encoder in place; a different rate or size is the share's capture restart.
    static func samePicture(appliedFPS: Int, appliedScale: Double, pickedFPS: Int, pickedScale: Double,
                            displayScale: Double?) -> Bool {
        appliedFPS == pickedFPS
            && effectiveScale(appliedScale, displayScale: displayScale) == effectiveScale(pickedScale, displayScale: displayScale)
    }

    /// Whether a settings change moved one of the quality knobs (the rate, the bitrate or the scale,
    /// home or away): what a scoped share's target follows. A non-quality toggle moves none.
    static func qualityMoved(from running: HostConfig, to next: HostConfig) -> Bool {
        running.maxFPS != next.maxFPS || running.bitrate != next.bitrate || running.captureScale != next.captureScale
            || running.awayBitrate != next.awayBitrate || running.awayCaptureScale != next.awayCaptureScale
    }
}
