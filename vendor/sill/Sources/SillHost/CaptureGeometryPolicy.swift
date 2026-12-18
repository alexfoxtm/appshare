import Foundation
import CoreGraphics
import StreamProtocol

/// The host's side of issue #340's capture geometry: which generation the picture is on, which
/// buffers may carry it, and which input still maps onto it.
///
/// Pure. `WindowGroupSession` decides when the canvas changes; this decides what a change means.
enum CaptureGeometryPolicy {
    /// One mapping from canvas points to encoded pixels.
    struct Stamp: Equatable, Sendable {
        var generation: UInt32
        var canvas: CGRect
        /// W inside the canvas, in canvas points.
        var shared: CGRect
        var companions: [CaptureGeometry.Companion]
        var pixelWidth: Int
        var pixelHeight: Int

        var message: CaptureGeometry {
            CaptureGeometry(generation: generation, canvas: canvas, shared: shared, companions: companions,
                             pixelWidth: pixelWidth, pixelHeight: pixelHeight)
        }
    }

    /// Counts generations. A generation starts on every change to the canvas, to W's place in it, to
    /// a companion, or to the encoded size; the same mapping keeps its number, so the message is
    /// sent only on a change.
    struct Lifeline: Equatable, Sendable {
        private(set) var generation: UInt32 = 0
        private var last: Stamp?

        mutating func next(canvas: CGRect, shared: CGRect, companions: [CaptureGeometry.Companion],
                           pixelWidth: Int, pixelHeight: Int) -> Stamp? {
            guard !canvas.isEmpty, pixelWidth > 0, pixelHeight > 0 else { return nil }
            if last?.canvas == canvas, last?.shared == shared, last?.companions == companions,
               last?.pixelWidth == pixelWidth, last?.pixelHeight == pixelHeight, let last {
                return last
            }
            generation &+= 1
            let stamp = Stamp(generation: generation, canvas: canvas, shared: shared, companions: companions,
                              pixelWidth: pixelWidth, pixelHeight: pixelHeight)
            last = stamp
            return stamp
        }

        /// The current stamp, for input that arrived after the change.
        var current: Stamp? { last }
    }

    /// What a frame delivered after a filter or size change is allowed to carry. Until a buffer of
    /// the new size and source arrives, buffers of the old picture are dropped: they are never
    /// labelled with the new mapping. A buffer at the new size is admitted from then on.
    struct BufferGate: Sendable {
        private(set) var generation: UInt32 = 0
        private var pending: (pixelWidth: Int, pixelHeight: Int, source: UInt32)?
        /// The display time of the cut taken before the filter was changed: a frame displayed at or
        /// before it is the old picture, even at the new size (a window move keeps the size).
        private var cut: UInt64 = 0
        private var proven = false

        mutating func begin(generation: UInt32, pixelWidth: Int, pixelHeight: Int, source: UInt32,
                            cut: UInt64 = 0) {
            self.generation = generation
            pending = (pixelWidth, pixelHeight, source)
            self.cut = cut
            proven = false
        }

        /// Whether this buffer is the new picture's. Before `begin`, everything is, as it always was.
        /// While waiting, a buffer must have the new size and source *and* have been displayed after
        /// the cut: the old picture at the same size is never labelled with the new mapping.
        mutating func admits(pixelWidth: Int, pixelHeight: Int, source: UInt32,
                             displayTime: UInt64? = nil) -> Bool {
            guard let pending else { return true }
            guard pixelWidth == pending.pixelWidth, pixelHeight == pending.pixelHeight, source == pending.source else {
                return false
            }
            guard !proven else { return true }
            guard let displayTime, displayTime > cut else { return false }
            proven = true
            return true
        }

        var awaitsFirstBuffer: Bool { pending != nil && !proven }
    }

    /// A press, move or scroll stamped with an older generation is dropped; a release always goes
    /// through, so no button stays held. No stamp (an older device) is admitted as before.
    static func admitsInput(generation: UInt32?, current: UInt32, isRelease: Bool) -> Bool {
        if isRelease { return true }
        guard let generation else { return true }
        return generation == current
    }

    /// A frame fraction on the canvas, in Mac points.
    static func point(_ fraction: CGPoint, in canvas: CGRect) -> CGPoint {
        CGPoint(x: canvas.minX + fraction.x * canvas.width,
                y: canvas.minY + fraction.y * canvas.height)
    }

    /// A Mac point back to a fraction of the canvas.
    static func fraction(of point: CGPoint, in canvas: CGRect) -> CGPoint {
        guard canvas.width > 0, canvas.height > 0 else { return .zero }
        return CGPoint(x: (point.x - canvas.minX) / canvas.width,
                       y: (point.y - canvas.minY) / canvas.height)
    }

    /// The geometry as it travels with a kind 8 message: the raw JSON key, beside the fields the
    /// device already writes, so an older host decodes its event and ignores it.
    static func stamp(_ geometry: UInt32, into payload: Data) -> Data {
        guard let object = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any] else { return payload }
        var changed = object
        changed["geometry"] = Int(geometry)
        return (try? JSONSerialization.data(withJSONObject: changed)) ?? payload
    }

    /// A kind 8 payload's generation, if it carries one.
    static func generation(from payload: Data) -> UInt32? {
        guard let object = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any],
              let raw = object["geometry"] as? NSNumber, raw.int64Value >= 0,
              raw.int64Value <= Int64(UInt32.max) else { return nil }
        return UInt32(raw.int64Value)
    }
}
