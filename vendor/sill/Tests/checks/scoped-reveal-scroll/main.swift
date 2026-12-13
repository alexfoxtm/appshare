import CoreGraphics
import Foundation

typealias R = RevealScroll
let visible = CGRect(x: 420, y: 31, width: 2140, height: 1317)   // Claude's conversation region, as measured
let anchorY = 700.0

// Slivers on the scroller's edge are out of view on the side they lie; 1×1 hidden text never is.
precondition(R.offscreen(CGRect(x: 600, y: 31, width: 500, height: 1), visible: visible, anchorY: anchorY, upward: true))
precondition(!R.offscreen(CGRect(x: 600, y: 31, width: 500, height: 1), visible: visible, anchorY: anchorY, upward: false))
precondition(R.offscreen(CGRect(x: 600, y: 1300, width: 500, height: 0), visible: visible, anchorY: anchorY, upward: false))
precondition(!R.offscreen(CGRect(x: 600, y: 1300, width: 500, height: 0), visible: visible, anchorY: anchorY, upward: true))
precondition(!R.offscreen(CGRect(x: 600, y: 31, width: 1, height: 1), visible: visible, anchorY: anchorY, upward: true))
precondition(!R.offscreen(CGRect(x: 10, y: 31, width: 300, height: 1), visible: visible, anchorY: anchorY, upward: true)) // beside
// True frames wholly past the edge (table rows); a visible one, or one taller than the view, is not a target.
precondition(R.offscreen(CGRect(x: 600, y: -1112, width: 732, height: 38), visible: visible, anchorY: anchorY, upward: true))
precondition(!R.offscreen(CGRect(x: 600, y: 20, width: 732, height: 38), visible: visible, anchorY: anchorY, upward: true))
precondition(R.offscreen(CGRect(x: 600, y: 1400, width: 732, height: 38), visible: visible, anchorY: anchorY, upward: false))
precondition(!R.offscreen(CGRect(x: 600, y: -3000, width: 732, height: 2000), visible: visible, anchorY: anchorY, upward: true))
precondition(!R.offscreen(CGRect(x: CGFloat.nan, y: 31, width: 500, height: 1), visible: visible, anchorY: anchorY, upward: true))

// Document order: [0] header button, [1..3] slivers above, [4] container, [5..7] visible leaves, [8,9] slivers below,
// [10] hidden 1×1, [11] composer.
let n: [R.Node] = [
    .init(frame: CGRect(x: 430, y: 39, width: 28, height: 28), leaf: true),
    .init(frame: CGRect(x: 600, y: 31, width: 500, height: 1), leaf: true),
    .init(frame: CGRect(x: 600, y: 31, width: 500, height: 1), leaf: true),
    .init(frame: CGRect(x: 600, y: 31, width: 500, height: 1), leaf: true),
    .init(frame: CGRect(x: 600, y: 31, width: 700, height: 1200), leaf: false),
    .init(frame: CGRect(x: 600, y: 100, width: 500, height: 40), leaf: true),
    .init(frame: CGRect(x: 600, y: 680, width: 500, height: 40), leaf: true),
    .init(frame: CGRect(x: 600, y: 1150, width: 500, height: 40), leaf: true),
    .init(frame: CGRect(x: 600, y: 1231, width: 500, height: 0), leaf: true),
    .init(frame: CGRect(x: 600, y: 1231, width: 500, height: 0), leaf: true),
    .init(frame: CGRect(x: 600, y: 900, width: 1, height: 1), leaf: true),
    .init(frame: CGRect(x: 600, y: 1240, width: 800, height: 60), leaf: true),
]
precondition(R.nearest(n, anchor: 6, anchorY: anchorY, visible: visible, upward: true) == 3)
precondition(R.nearest(n, anchor: 6, anchorY: anchorY, visible: visible, upward: false) == 8)
precondition(R.nearest(n, anchor: 6, anchorY: anchorY, visible: visible, upward: true, excluded: { $0 == 3 }) == 2)
precondition(R.nearest(n, anchor: 6, anchorY: anchorY, visible: visible, upward: false, excluded: { $0 == 8 || $0 == 9 }) == nil)
// The anchor a container before its content: the region's nearest.
precondition(R.nearest(n, anchor: 0, anchorY: anchorY, visible: visible, upward: true) == 3)
precondition(R.nearest(n, anchor: nil, anchorY: anchorY, visible: visible, upward: false) == 8)
// A sliver that has children is a container, never the target.
var withContainer = n
withContainer[4] = .init(frame: CGRect(x: 600, y: 31, width: 700, height: 1), leaf: false)
precondition(R.nearest(withContainer, anchor: 6, anchorY: anchorY, visible: visible, upward: true) == 3)
precondition(R.nearest(withContainer, anchor: 5, anchorY: anchorY, visible: visible, upward: true) == 3)
precondition(R.nearest(Array(n[4...7]), anchor: 2, anchorY: anchorY, visible: visible, upward: true) == nil)

// The reference: a visible leaf between target and anchor, by the side that survives the move.
precondition(R.reference(n, target: 3, anchor: 6, visible: visible, upward: true) == 5)
precondition(R.reference(n, target: 8, anchor: 6, visible: visible, upward: false) == 7)
precondition(R.reference(n, target: 3, anchor: nil, visible: visible, upward: true) == nil)
precondition(R.reference(n, target: 3, anchor: 0, visible: visible, upward: true) == nil)
precondition(R.reference(n, target: 3, anchor: 6, visible: visible, upward: false) == nil)
precondition(R.shift(from: CGRect(x: 0, y: 100, width: 10, height: 40), to: CGRect(x: 0, y: 600, width: 10, height: 40), upward: true) == 500)
precondition(R.shift(from: CGRect(x: 0, y: 1150, width: 10, height: 40), to: CGRect(x: 0, y: 31, width: 10, height: 9), upward: false) == -1150)
precondition(R.shift(from: CGRect(x: 0, y: 100, width: 10, height: 40), to: CGRect(x: 0, y: 31, width: 10, height: 1), upward: true) == nil)
precondition(R.shift(from: CGRect(x: 0, y: 100, width: 10, height: 40), to: nil, upward: true) == nil)

// The account: owed after the threshold, one reveal at a time, measured, credit, reversal, dead ends.
let t = 158.0
var p = R.Progress()
precondition(!p.due(now: 10, threshold: t))
p.add(100); precondition(!p.due(now: 10, threshold: t))
p.add(60); precondition(p.due(now: 10, threshold: t) && p.upward)
precondition(!p.due(now: 10, threshold: 0))
p.sent(now: 10)
p.add(400); precondition(!p.due(now: 10.5, threshold: t))              // waits for its measure
precondition(!p.settled(now: 10.01) && p.settled(now: 10.05))
precondition(!p.measured(650))                                         // 560 owed, 650 moved
precondition(p.pending == 0 && abs(p.credit - 90) < 1e-9)
p.add(50); precondition(p.pending == 0 && abs(p.credit - 40) < 1e-9)   // the finger catches up
p.add(200); precondition(p.pending == 160 && p.credit == 0)
precondition(!p.due(now: 10.05, threshold: t) && p.due(now: 10.09, threshold: t)) // interval since the last
p.attempted(now: 10.09)
precondition(!p.due(now: 10.10, threshold: t) && p.due(now: 10.18, threshold: t))
p.sent(now: 10.18)
precondition(p.measured(nil) && p.dead == 1 && p.pending == 160)
p.add(-30); precondition(!p.upward && p.pending == 30 && p.credit == 0) // reversal starts over
p.add(-200); p.sent(now: 11)
precondition(p.measured(0.3) && !p.ended && p.pending == 230)           // dead once
p.sent(now: 12)
precondition(p.measured(40) && p.ended && p.pending == 0)               // moved the wrong way: dead twice, ended
p.add(-500); precondition(!p.due(now: 20, threshold: t))
p.add(300); precondition(p.upward && !p.ended && p.due(now: 20, threshold: t)) // the other way still goes
p.end(); precondition(p.ended)
var r = R.Progress(); r.add(120); r.add(-20)
precondition(!r.upward && r.pending == 20)                               // reversal drops what was owed
r.sent(now: 100); r.add(15)
precondition(!r.awaiting && !r.measured(-150) && r.dead == 0 && r.pending == 15)
var q = R.Progress(); precondition(!q.measured(100))                    // nothing sent: nothing measured
q.add(.nan); q.add(0); precondition(q.direction == 0)
print("scoped-reveal-scroll: ok")
