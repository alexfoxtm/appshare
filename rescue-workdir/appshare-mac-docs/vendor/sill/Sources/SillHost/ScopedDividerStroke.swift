import CoreGraphics
import Foundation
import StreamProtocol

/// AppShare: the pure part of a live divider drag (`Hello.scopedDivider`, `WindowList.scopedDivider`, kind 205):
/// what counts as a verified divider, the descriptor it publishes, and one stroke's state, turned into the pointer
/// steps the driver posts (ScopedDividerDriver). No Accessibility, no events. Checked by Tests/checks/scoped-divider.
enum ScopedDividerRules {
    /// Numerical slack only: a device clamps a near miss into the advertised rectangle, so the anchor it sends lies in
    /// it (half-open) up to rounding.
    static let anchorTolerance = 1e-6
    /// Points the pointer must move from the grab point before the button goes down: a tap is never a click.
    static let pressSlop = 2.0
    /// A stroke with no step for this long (a lost `end`), or older than `maxStroke`, is released.
    static let stepTimeout: TimeInterval = 1.0
    static let maxStroke: TimeInterval = 30
    /// A measurement older than this is not published.
    static let freshness: TimeInterval = 1.5
    /// Points of slack between the divider, its value and the sidebar it sizes.
    static let tolerance = 4.0
    /// A divider is a thin vertical bar: at most this wide, at least this share of the window's height.
    static let maxWidth = 24.0
    static let minHeightShare = 0.4

    /// A measured divider: the window's frame, the splitter's frame, the point proved to hit it, its value and range
    /// (points, the sidebar's width), and the sidebar's frame. Screen points, top-left origin (AX and CGWindowList).
    struct Geometry: Equatable {
        var window: CGRect
        var divider: CGRect
        var grab: CGPoint
        var value: Double
        var minValue: Double
        var maxValue: Double
        var sidebar: CGRect
    }

    /// Whether a measurement is a verified left-sidebar divider: a thin, tall vertical bar inside the window, its value
    /// in its range (a range that allows movement), the sidebar it sizes from the window's left edge to the bar with that
    /// width, and the grab point inside the bar.
    static func verified(_ g: Geometry) -> Bool {
        let numbers = [g.value, g.minValue, g.maxValue, Double(g.grab.x), Double(g.grab.y)]
        guard numbers.allSatisfy(\.isFinite), g.window.width > 0, g.window.height > 0,
              g.window.contains(g.divider), g.divider.width > 0, Double(g.divider.width) <= maxWidth,
              Double(g.divider.height) >= minHeightShare * Double(g.window.height),
              g.minValue >= 0, g.minValue < g.maxValue, g.value >= g.minValue - 0.5, g.value <= g.maxValue + 0.5,
              g.divider.contains(g.grab) else { return false }
        let sidebar = g.sidebar
        return sidebar.width > 0 && abs(Double(sidebar.width) - g.value) <= tolerance
            && abs(Double(sidebar.minX - g.window.minX)) <= tolerance
            && abs(Double(sidebar.maxX - g.divider.midX)) <= tolerance
            && Double(sidebar.height) >= minHeightShare * Double(g.window.height)
            && g.window.insetBy(dx: -1, dy: -1).contains(sidebar)
    }

    /// The divider's rectangle normalized to the window, rounded so jitter below a ten-thousandth keeps the token.
    static func normalized(_ g: Geometry) -> (x: Double, y: Double, width: Double, height: Double) {
        func r(_ v: CGFloat) -> Double { (Double(v) * 10_000).rounded() / 10_000 }
        let w = g.window
        return (r((g.divider.minX - w.minX) / w.width), r((g.divider.minY - w.minY) / w.height),
                r(g.divider.width / w.width), r(g.divider.height / w.height))
    }

    /// Where the pointer goes for a cumulative `delta` (window widths): from the grab point, horizontally only, by at
    /// most the divider's own range from its value at the start, and never outside the window. Nil for a delta this
    /// contract does not take.
    static func pointerX(delta: Double, geometry g: Geometry) -> Double? {
        guard delta.isFinite, abs(delta) <= 1 else { return nil }
        let wanted = delta * Double(g.window.width)
        let moved = min(max(wanted, g.minValue - g.value), g.maxValue - g.value)
        let x = Double(g.grab.x) + moved
        return min(max(x, Double(g.window.minX) + 1), Double(g.window.maxX) - 1)
    }

    /// The horizontal strip the pointer can reach in a stroke, at the grab point's height: what must stay uncovered.
    static func corridor(_ g: Geometry) -> CGRect {
        let low = pointerX(delta: -1, geometry: g) ?? Double(g.grab.x)
        let high = pointerX(delta: 1, geometry: g) ?? Double(g.grab.x)
        return CGRect(x: low - 2, y: Double(g.grab.y) - 2, width: high - low + 4, height: 4)
    }
}

/// One stroke at a time. `receive` turns a kind 205 step into the pointer steps to post: the button goes down at the
/// grab point only once the pointer would move `pressSlop`, every move after drags along the clamped line, `end`
/// releases where the pointer is, `cancel` drags back to the grab point and releases there (the width it had).
struct ScopedDividerStroke {
    enum Step: Equatable {
        case down(CGPoint)
        case drag(CGPoint)
        case up(CGPoint)
    }

    struct Active: Equatable {
        let stroke: String
        let anchorX: Double
        let anchorY: Double
        let geometry: ScopedDividerRules.Geometry
        let began: TimeInterval
        var pressed = false
        var lastX: Double
        var lastStep: TimeInterval
    }

    private(set) var active: Active?

    var pressed: Bool { active?.pressed == true }

    /// A step for `descriptor` (the published one) with `geometry` (measured fresh for a `begin`). Steps of another
    /// token or stroke, or with a moved anchor, are ignored. A `begin` while another stroke is open releases that
    /// one first.
    mutating func receive(_ drag: ScopedDividerDrag, descriptor: ScopedDivider?,
                          geometry: ScopedDividerRules.Geometry?, now: TimeInterval) -> [Step] {
        guard drag.isValid, let descriptor, descriptor.isValid, drag.token == descriptor.token else { return [] }
        var steps: [Step] = []
        if drag.phase == .begin {
            if active?.stroke == drag.stroke { return [] }
            steps += abort(restore: false)
            let t = ScopedDividerRules.anchorTolerance
            guard let geometry, ScopedDividerRules.verified(geometry),
                  drag.x >= descriptor.x - t, drag.x < descriptor.x + descriptor.width + t,
                  drag.y >= descriptor.y - t, drag.y < descriptor.y + descriptor.height + t else { return steps }
            active = Active(stroke: drag.stroke, anchorX: drag.x, anchorY: drag.y, geometry: geometry, began: now,
                            lastX: Double(geometry.grab.x), lastStep: now)
        }
        guard var current = active, current.stroke == drag.stroke,
              current.anchorX == drag.x, current.anchorY == drag.y else { return steps }
        // A step after the stroke's deadline is not taken: the stroke is released where it is (the watchdog's tick may
        // not have come yet).
        if expired(now: now) { return steps + abort(restore: false) }
        if drag.phase == .cancel {
            return steps + abort(restore: true)
        }
        current.lastStep = now
        let grab = current.geometry.grab
        if let x = ScopedDividerRules.pointerX(delta: drag.delta, geometry: current.geometry) {
            if !current.pressed, abs(x - Double(grab.x)) >= ScopedDividerRules.pressSlop {
                steps.append(.down(grab))
                current.pressed = true
            }
            if current.pressed, x != current.lastX {
                steps.append(.drag(CGPoint(x: x, y: grab.y)))
                current.lastX = x
            }
        }
        if drag.phase == .end {
            if current.pressed { steps.append(.up(CGPoint(x: current.lastX, y: grab.y))) }
            active = nil
        } else {
            active = current
        }
        return steps
    }

    /// Ends the open stroke: a held button is released where the pointer is, or, with `restore` (only the device's own
    /// `cancel`), after dragging back to the grab point. Nothing for a stroke whose button never went down. Loss of
    /// validity and a local takeover never restore: the driver posts only the release.
    mutating func abort(restore: Bool) -> [Step] {
        guard let current = active else { return [] }
        active = nil
        guard current.pressed else { return [] }
        let grab = current.geometry.grab
        if restore, current.lastX != Double(grab.x) { return [.drag(grab), .up(grab)] }
        return [.up(CGPoint(x: current.lastX, y: grab.y))]
    }

    /// Whether the open stroke lost its steps (no `end`) or ran too long.
    func expired(now: TimeInterval) -> Bool {
        guard let current = active else { return false }
        return now - current.lastStep > ScopedDividerRules.stepTimeout || now - current.began > ScopedDividerRules.maxStroke
            || now < current.lastStep
    }
}

/// The live divider sink's order when it moves the Mac's pointer. The move runs, then `renew`.
/// `renew` only schedules the darkening's hide-again; it does not post. The driver's mouse post
/// stays after `warp` returns, in the same turn, and `beforePointer` stays immediately before that.
enum ScopedDividerPointer {
    static func warpThenRenew(move: () -> Void, renew: () -> Void) {
        move()
        renew()
    }
}
