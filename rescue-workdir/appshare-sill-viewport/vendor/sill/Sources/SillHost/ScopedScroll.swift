import CoreGraphics
import Foundation

/// AppShare: continuous scrolling of the one shared window (`Hello.scopedScroll`, `WindowList.scopedScroll`). Pure:
/// the arithmetic and the stroke's state, no Accessibility (ScopedAXActions does that). Checked by
/// Tests/checks/scoped-scroll.
///
/// A device that said 1 sends `InputEvent.scroll(x, y, dx, dy)` at its frame rate: (x, y) the stroke's anchor, held
/// from `scrollGesture(.began)` through the inertia; dx/dy the fraction of the frame the content moves in this event,
/// natural sign (+dy content down, revealing what is above; +dx content right, revealing what is to the left), as a
/// Mac trackpad with natural scrolling moves it under the fingers. Any other device keeps the one page per swipe.
enum ScopedScroll {
    /// The generation this host speaks: 1 is the contract above.
    static let generation = 1
    /// Points that wait for more before a write, so a small move never jumps.
    static let minimumWrite = 0.5
    /// A pause longer than this, or an anchor moved further than `anchorSlop`, starts a new stroke (a new hit test).
    static let strokeGap: TimeInterval = 0.6
    static let anchorSlop = 0.02
    /// A scroll area that exposes no extent gets at most one page per stroke and axis, after this much travel (frame
    /// fractions): no claim to precision it cannot keep.
    static let pageTravel = 0.25

    /// Whether a delta is one this contract takes: finite, each axis within one frame, not both zero.
    static func accepts(dx: Double, dy: Double) -> Bool {
        dx.isFinite && dy.isFinite && abs(dx) <= 1 && abs(dy) <= 1 && (dx != 0 || dy != 0)
    }

    /// The scroll bar value change (0…1 over the scrollable range) that moves the content `contentPoints` the way the
    /// finger went: positive points are content moving down (or right), which takes the bar toward 0. Nil when the
    /// extent says there is nothing to scroll or makes no sense.
    static func valueStep(contentPoints: Double, visible: Double, document: Double) -> Double? {
        guard contentPoints.isFinite, visible.isFinite, document.isFinite, visible > 0, document > 0 else { return nil }
        let range = document - visible
        guard range >= 1 else { return nil }
        return -contentPoints / range
    }

    /// The page action that moves content the way a delta does, for an area that only has page actions.
    static func pageAction(vertical: Bool, delta: Double) -> String {
        vertical ? (delta > 0 ? "AXScrollUpByPage" : "AXScrollDownByPage")
                 : (delta > 0 ? "AXScrollLeftByPage" : "AXScrollRightByPage")
    }

    /// One axis of one stroke: the points not yet written, the travel toward a page, and whether its page went.
    struct Axis: Equatable {
        var pending = 0.0
        var travel = 0.0
        var paged = false

        /// Adds a delta (`fraction` of `extent` points). Returns the points to write now, if any; the rest waits.
        mutating func proportional(_ fraction: Double, extent: Double) -> Double? {
            pending += fraction * extent
            guard abs(pending) >= ScopedScroll.minimumWrite else { return nil }
            defer { pending = 0 }
            return pending
        }

        /// Adds a delta for an area with page actions only. Returns the page's direction once, when the stroke has
        /// gone `pageTravel` one way.
        mutating func page(_ fraction: Double) -> Double? {
            guard !paged else { return nil }
            if travel != 0, (travel > 0) != (fraction > 0), fraction != 0 { travel = 0 }
            travel += fraction
            guard abs(travel) >= ScopedScroll.pageTravel else { return nil }
            paged = true
            return travel
        }
    }

    /// The anchor and timing that decide when a stroke ends, and the frame its points were measured in.
    struct Stroke {
        let x: Double
        let y: Double
        let frame: CGRect
        var last: TimeInterval
        var horizontal = Axis()
        var vertical = Axis()

        /// Whether this stroke still holds for an event at (x, y) at `now` in `frame`.
        func continues(x: Double, y: Double, frame: CGRect, now: TimeInterval) -> Bool {
            frame == self.frame && now - last <= ScopedScroll.strokeGap && now >= last
                && abs(x - self.x) <= ScopedScroll.anchorSlop && abs(y - self.y) <= ScopedScroll.anchorSlop
        }
    }
}
