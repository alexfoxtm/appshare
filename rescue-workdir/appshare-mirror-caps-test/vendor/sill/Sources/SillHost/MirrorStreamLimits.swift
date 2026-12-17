import Foundation

/// The picture a Mirror encoder runs at, from what its viewer asked: the requested limits made
/// effective.
///
/// A viewer's viewport carries two requests: `fps` (its panel's rate, 24 to 120) and
/// `maxStreamLongEdge` (1280, 1920, 2560 or 3840; nil is automatic). Neither is the picture the
/// encoder gets. A limit can be larger than the source (a 4K choice over a 1080p window): the
/// output is never upscaled past the source. A capped side is rounded down to even (HEVC wants even
/// sides) and kept at 2 or more. And the rate is held to what the hardware encoder keeps up with at
/// the *output's* size (`StreamRate`): the same 120 asked of a 4K picture is 60, while its 1080p
/// output fits 120. That is why the rate is worked out here, after the size, not from the source's
/// pixels.
///
/// `bitrateScale` is the share of the source's pixel rate this picture keeps (pixels × rate over
/// the source's pixels × its rate), so the bitrate knob follows the picture a viewer picks rather
/// than staying at the full display's.
///
/// A requested limit only changes this encoder; the capture and the picture grant stay live. The
/// encoder keeps the last request beside what its running session does, and a frame hands over to
/// the new session: what a viewer picks is not what the running picture is until that session takes
/// its first frame (HEVCEncoder's `requestedOutput` and `activeOutput`).
///
/// Pure: Foundation and StreamRate. Checked on its own with swiftc
/// (Tests/checks/mirror-stream-limits).
enum MirrorStreamLimits {
    struct Output: Equatable {
        let width: Int
        let height: Int
        let fps: Int
        let bitrateScale: Double
    }

    /// The output for a source of `width`×`height` pixels at `baseFPS` (the running encoder's rate),
    /// a viewer asking `fps` (0: nothing said, so the base rate) and `maxLongEdge` (nil or 0: no
    /// pixel limit), with `software` the encoder's own StreamRate rule (it has no hardware budget).
    static func output(width: Int, height: Int, baseFPS: Int, software: Bool,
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
}
