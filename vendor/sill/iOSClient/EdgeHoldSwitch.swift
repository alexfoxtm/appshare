import CoreGraphics
import Foundation

/// Apple window mode: a press-and-hold on the left or right edge of the stage
/// steps to the adjacent approved window. The lift is the end of that hold,
/// not a click. A point that is not an edge, a session that is not showing a
/// window, and a side with no neighbour leave the picture's own hold alone.
///
/// The stage's existing long press (`TouchHold.press`) is the hold. This type
/// only decides which window, and that the lift must not click. Pure:
/// CoreGraphics and Foundation only, checked in Tests/checks/edge-hold-switch.
enum EdgeHoldSwitch {
    /// Points from the stage's left or right edge that count as that edge.
    static let band: CGFloat = 36

    struct Stage: Equatable {
        var width: CGFloat
        var height: CGFloat
    }

    struct Context: Equatable {
        var windowMode: Bool
        var ids: [UInt32]
        var selected: UInt32?
    }

    struct Decision: Equatable {
        var switchTo: UInt32
        /// Always false. The finger coming up must not click.
        var clickOnRelease: Bool
    }

    enum Side: Equatable {
        case left
        case right
    }

    static func side(of point: CGPoint, in stage: Stage) -> Side? {
        guard stage.width > band * 2, stage.height > 0,
              point.x >= 0, point.y >= 0,
              point.x <= stage.width, point.y <= stage.height else { return nil }
        if point.x <= band { return .left }
        if stage.width - point.x <= band { return .right }
        return nil
    }

    /// The neighbour in the order the caller gives. That order is the tab
    /// strip, left to right. The left edge steps back, the right edge steps
    /// forward, and neither wraps.
    static func neighbor(_ side: Side, ids: [UInt32], selected: UInt32) -> UInt32? {
        guard let index = ids.firstIndex(of: selected) else { return nil }
        let next = side == .left ? index - 1 : index + 1
        guard ids.indices.contains(next) else { return nil }
        return ids[next]
    }

    static func decide(point: CGPoint, stage: Stage, context: Context) -> Decision? {
        guard context.windowMode, let selected = context.selected,
              let side = side(of: point, in: stage),
              let id = neighbor(side, ids: context.ids, selected: selected) else { return nil }
        return Decision(switchTo: id, clickOnRelease: false)
    }

    /// One recognized long press. The overlay asks `began` when the hold fires,
    /// `tapShouldClick` if the tap recognizer also sees the lift, and
    /// `expireRelease` on the next turn so a later tap still clicks.
    struct Finger: Equatable {
        private(set) var generation = 0
        private var swallowTap = false
        private var holdingEdge = false

        var blocksPan: Bool { holdingEdge }

        mutating func began(point: CGPoint, stage: Stage, context: Context) -> UInt32? {
            generation &+= 1
            swallowTap = false
            holdingEdge = false
            guard let decision = EdgeHoldSwitch.decide(point: point, stage: stage, context: context) else { return nil }
            swallowTap = !decision.clickOnRelease
            holdingEdge = true
            return decision.switchTo
        }

        mutating func tapShouldClick() -> Bool {
            guard swallowTap else { return true }
            swallowTap = false
            return false
        }

        mutating func expireRelease(generation seen: Int) {
            guard seen == generation else { return }
            swallowTap = false
            holdingEdge = false
        }
    }
}
