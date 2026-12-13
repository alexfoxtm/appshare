import CoreGraphics
import Foundation
import StreamProtocol

/// A recorder for one TouchHold gesture. Feed it the normalized anchor and moves after
/// TouchHold passes its slop. Finish once on lift or discard the recorder on cancellation.
struct ScopedSelectStroke {
    typealias Point = ScopedSelectDrag.Point

    private let stroke = UUID()
    private let beganAt: TimeInterval
    private let viewSize: CGSize
    private var finished = false
    private var points: [Point] = []

    init?(anchor: Point, viewSize: CGSize, beganAt: TimeInterval) {
        guard anchor.isValid, beganAt.isFinite,
              viewSize.width.isFinite, viewSize.height.isFinite, viewSize.width > 0, viewSize.height > 0 else { return nil }
        self.beganAt = beganAt
        self.viewSize = viewSize
        points = [Self.wirePoint(anchor)]
    }

    mutating func append(_ point: Point) {
        guard !finished, point.isValid else { return }
        let sample = Self.wirePoint(point)
        guard sample != points.last else { return }
        points.append(sample)
        guard points.count > ScopedSelectDrag.maxPoints else { return }

        // Remove the interior sample closest to the segment through its neighbors.
        // Measuring in view points favors turns over straight motion, even on a wide window.
        var least = 1
        var smallest = Double.infinity
        for i in 1..<(points.count - 1) {
            let error = turnError(at: i)
            if error < smallest {
                smallest = error
                least = i
            }
        }
        points.remove(at: least)
    }

    mutating func finish(grant: UUID, at liftedAt: TimeInterval) -> ScopedSelectDrag? {
        guard !finished else { return nil }
        finished = true
        let milliseconds = (liftedAt - beganAt) * 1_000
        guard milliseconds.isFinite, (0...Double(ScopedSelectDrag.maxHeldMs)).contains(milliseconds),
              points.count >= 2 else { return nil }
        return ScopedSelectDrag(grant: grant, stroke: stroke, points: points, heldMs: Int(milliseconds))
    }

    private static func wirePoint(_ point: Point) -> Point {
        // Keep every 64-point path under the wire cap, with subpixel precision at stream sizes.
        let units = 1_000_000.0
        func quantize(_ value: Double) -> Double { (value * units).rounded(.down) / units }
        return Point(x: quantize(point.x), y: quantize(point.y))
    }

    private func turnError(at i: Int) -> Double {
        let start = points[i - 1], middle = points[i], end = points[i + 1]
        let dx = (end.x - start.x) * viewSize.width, dy = (end.y - start.y) * viewSize.height
        let x = (middle.x - start.x) * viewSize.width, y = (middle.y - start.y) * viewSize.height
        let lengthSquared = dx * dx + dy * dy
        let fraction = lengthSquared > 0 ? min(1, max(0, (x * dx + y * dy) / lengthSquared)) : 0
        return hypot(x - fraction * dx, y - fraction * dy)
    }
}
