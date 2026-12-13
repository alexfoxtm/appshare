import CoreGraphics
import Foundation

/// AppShare: continuous scroll's last resort (`Hello.scopedScroll` 1) for a web view whose scroll areas expose
/// neither a writable scroll bar nor page actions, as Chromium and Electron apps (Claude Desktop among them) do: an
/// overflow container is a plain AXGroup there, and the only public write that moves its content is
/// `AXScrollToVisible` on a descendant. Pure: the geometry and the stroke's arithmetic. ScopedRevealScroller does the
/// Accessibility. Checked by Tests/checks/scoped-reveal-scroll.
///
/// What Chromium gives, measured on Claude Desktop (read only) and on a synthetic Chromium fixture:
/// - a descendant's frame is clipped to its scroller: one that is out of view collapses to a sliver (height 0 or 1,
///   its own width) on the scroller's edge, so slivers above the finger are content above the view and slivers below
///   are content below. Visually hidden text (1×1) is not a sliver. Some elements (table rows and cells) keep their
///   true frame, wholly outside the view.
/// - `AXScrollToVisible` centers an element that is not wholly visible and changes neither focus nor selection.
///
/// So one reveal moves content by about half the view, not by the finger's points: the finger's travel adds up, a
/// reveal goes out once it reaches `threshold` of the view, and the measured move is set against it, so a long
/// stroke reveals about as much as the finger travelled. A reveal that moves nothing marks its element dead; two in
/// a row, or no content past the edge, end that direction for the stroke. Nothing is reported as scrolled unless a
/// move was measured.
enum RevealScroll {
    /// Finger travel, as a fraction of the visible height, owed before a reveal goes out.
    static let threshold = 0.12
    /// The shortest time between two reveals, and the wait before a reveal's move is measured.
    static let interval: TimeInterval = 0.08
    static let settle: TimeInterval = 0.03
    /// Bounds for one snapshot of the region.
    static let maxNodes = 2500
    static let snapshotBudget: TimeInterval = 0.1
    /// Reveals in a row that move nothing before a direction ends.
    static let maxDead = 2

    /// One element of a region's snapshot, in document order: its frame and whether it has no children.
    struct Node: Equatable {
        var frame: CGRect
        var leaf: Bool
    }

    /// Whether `frame` is content out of view in the direction `upward` (content above the view, revealed when the
    /// finger moves down) within the visible rectangle, for a stroke anchored at `anchorY`.
    static func offscreen(_ frame: CGRect, visible: CGRect, anchorY: Double, upward: Bool) -> Bool {
        guard frame.minX.isFinite, frame.minY.isFinite, frame.width.isFinite, frame.height.isFinite,
              frame.width > 1, frame.height >= 0,
              frame.maxX > visible.minX, frame.minX < visible.maxX else { return false }
        if frame.height <= 1 {
            // A sliver: the scroller clipped it to its edge on the side it lies.
            return upward ? frame.minY <= anchorY : frame.minY >= anchorY
        }
        // A true frame wholly past the view; one taller than the view would land anywhere when centered.
        guard frame.height <= visible.height * 0.9 else { return false }
        return upward ? frame.maxY <= visible.minY + 0.5 : frame.minY >= visible.maxY - 0.5
    }

    /// Whether `frame` is wholly visible, not a sliver: a reference whose move can be measured.
    static func measurable(_ frame: CGRect, visible: CGRect) -> Bool {
        frame.height > 4 && frame.width > 1 && visible.insetBy(dx: 0, dy: 2).contains(frame)
    }

    /// The leaf nearest the view in that direction: scanning away from the anchor's index in document order, then,
    /// when the anchor is a container whose content follows it, the nearest of the whole region. `excluded` skips dead
    /// elements.
    static func nearest(_ nodes: [Node], anchor: Int?, anchorY: Double, visible: CGRect, upward: Bool,
                        excluded: (Int) -> Bool = { _ in false }) -> Int? {
        func usable(_ i: Int) -> Bool {
            nodes[i].leaf && !excluded(i) && offscreen(nodes[i].frame, visible: visible, anchorY: anchorY, upward: upward)
        }
        if let anchor, nodes.indices.contains(anchor) {
            let order = upward ? Array((0..<anchor).reversed()) : Array((anchor + 1)..<nodes.count)
            if let found = order.first(where: usable) { return found }
        }
        // Content above the view precedes what is visible, content below follows it.
        return upward ? nodes.indices.last(where: usable) : nodes.indices.first(where: usable)
    }

    /// A visible leaf between the target and the anchor (the same scroller's content) whose move survives the
    /// reveal longest: the topmost when content moves down, the bottommost when it moves up.
    static func reference(_ nodes: [Node], target: Int, anchor: Int?, visible: CGRect, upward: Bool) -> Int? {
        guard let anchor, nodes.indices.contains(anchor), nodes.indices.contains(target) else { return nil }
        guard upward ? target < anchor : anchor < target else { return nil }
        let range = upward ? (target + 1)...anchor : anchor...(target - 1)
        let usable = range.filter { nodes[$0].leaf && measurable(nodes[$0].frame, visible: visible) }
        return upward ? usable.min { nodes[$0].frame.minY < nodes[$1].frame.minY }
                      : usable.max { nodes[$0].frame.maxY < nodes[$1].frame.maxY }
    }

    /// The move of a reference between two frames, content-down positive: its top when content moves down, its bottom
    /// when it moves up (the edge the scroller cannot have clipped). Nil when it is gone from view.
    static func shift(from old: CGRect, to new: CGRect?, upward: Bool) -> Double? {
        guard let new, new.height > 1, new.minY.isFinite, new.maxY.isFinite else { return nil }
        return upward ? new.minY - old.minY : new.maxY - old.maxY
    }

    /// One stroke's account: points the finger owes in its direction, points already moved past it, and whether a
    /// reveal waits to be measured.
    struct Progress: Equatable {
        /// +1 content down (reveal above), -1 content up (reveal below), 0 before the first delta.
        private(set) var direction = 0.0
        private(set) var pending = 0.0
        private(set) var credit = 0.0
        private(set) var awaiting = false
        private(set) var last = -Double.infinity
        private(set) var dead = 0
        private(set) var endedUp = false
        private(set) var endedDown = false

        var upward: Bool { direction > 0 }
        var ended: Bool { direction > 0 ? endedUp : direction < 0 ? endedDown : false }

        /// Adds the finger's points (content-down positive). A reversal starts the account over in the new direction.
        mutating func add(_ points: Double) {
            guard points.isFinite, points != 0 else { return }
            let sign: Double = points > 0 ? 1 : -1
            if sign != direction {
                direction = sign
                awaiting = false
                pending = 0
                credit = 0
                dead = 0
            }
            var owed = abs(points)
            let used = min(credit, owed)
            credit -= used
            owed -= used
            pending += owed
        }

        /// Whether a reveal is due: enough owed, the last one measured and not too recent, the direction not ended.
        func due(now: TimeInterval, threshold: Double) -> Bool {
            !awaiting && !ended && direction != 0 && threshold > 0 && pending >= threshold
                && now - last >= RevealScroll.interval
        }

        /// Whether the last reveal has had time to show its move.
        func settled(now: TimeInterval) -> Bool { awaiting && now - last >= RevealScroll.settle }

        mutating func sent(now: TimeInterval) {
            awaiting = true
            last = now
        }

        mutating func attempted(now: TimeInterval) {
            last = now
        }

        /// The measured move of the last reveal (content-down positive), or nil when it could not be measured.
        /// Returns whether its element moved nothing (dead).
        @discardableResult
        mutating func measured(_ shift: Double?) -> Bool {
            guard awaiting else { return false }
            awaiting = false
            let moved = (shift ?? 0) * direction
            guard moved.isFinite, moved >= 1 else {
                dead += 1
                if dead >= RevealScroll.maxDead { end() }
                return true
            }
            dead = 0
            if moved >= pending {
                credit += moved - pending
                pending = 0
            } else {
                pending -= moved
            }
            return false
        }

        /// Nothing more to reveal this way in this stroke.
        mutating func end() {
            if direction > 0 { endedUp = true } else if direction < 0 { endedDown = true }
            pending = 0
        }
    }
}
