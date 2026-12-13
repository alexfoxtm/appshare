import Foundation

func near(_ a: Double?, _ b: Double) -> Bool { a.map { abs($0 - b) < 1e-9 } ?? false }

// The deltas this contract takes.
precondition(ScopedScroll.accepts(dx: 0, dy: 0.01) && ScopedScroll.accepts(dx: -0.3, dy: 0))
precondition(ScopedScroll.accepts(dx: 1, dy: -1))
for (dx, dy) in [(0.0, 0.0), (.nan, 0.1), (0.1, .infinity), (1.01, 0), (0, -1.5)] {
    precondition(!ScopedScroll.accepts(dx: dx, dy: dy))
}

// Proportional: 100 points of a 2,000-point document in a 1,000-point view is a tenth of the range. Content moving down
// (+) takes the bar toward its start, as a natural trackpad stroke downward does; up takes it toward its end.
precondition(near(ScopedScroll.valueStep(contentPoints: 100, visible: 1000, document: 2000), -0.1))
precondition(near(ScopedScroll.valueStep(contentPoints: -100, visible: 1000, document: 2000), 0.1))
precondition(ScopedScroll.valueStep(contentPoints: 10, visible: 1000, document: 1000) == nil)
precondition(ScopedScroll.valueStep(contentPoints: 10, visible: 1000, document: 900) == nil)
precondition(ScopedScroll.valueStep(contentPoints: 10, visible: 0, document: 900) == nil)
precondition(ScopedScroll.valueStep(contentPoints: .nan, visible: 100, document: 900) == nil)

// Small moves wait and add up; nothing is lost and nothing jumps.
var axis = ScopedScroll.Axis()
precondition(axis.proportional(0.0005, extent: 800) == nil)          // 0.4 pt
precondition(near(axis.proportional(0.0005, extent: 800), 0.8))       // 0.8 pt in all
precondition(axis.pending == 0)
precondition(near(axis.proportional(-0.01, extent: 800), -8))

// Pages, for an area without an extent: once per stroke, after a quarter of the frame one way; a reversal starts over.
var paged = ScopedScroll.Axis()
precondition(paged.page(0.1) == nil && paged.page(-0.2) == nil && paged.page(-0.04) == nil)
precondition(paged.page(-0.02).map { $0 < 0 } == true)
precondition(paged.page(-0.5) == nil && paged.page(0.9) == nil)
precondition(ScopedScroll.pageAction(vertical: true, delta: 0.3) == "AXScrollUpByPage")
precondition(ScopedScroll.pageAction(vertical: true, delta: -0.3) == "AXScrollDownByPage")
precondition(ScopedScroll.pageAction(vertical: false, delta: 0.3) == "AXScrollLeftByPage")
precondition(ScopedScroll.pageAction(vertical: false, delta: -0.3) == "AXScrollRightByPage")

// A stroke holds its anchor through small jitter and inertia; a pause, a moved anchor or a refit ends it.
let frame = CGRect(x: 10, y: 20, width: 800, height: 600)
let stroke = ScopedScroll.Stroke(x: 0.5, y: 0.5, frame: frame, last: 100)
precondition(stroke.continues(x: 0.51, y: 0.49, frame: frame, now: 100.5))
precondition(!stroke.continues(x: 0.5, y: 0.5, frame: frame, now: 100.7))
precondition(!stroke.continues(x: 0.6, y: 0.5, frame: frame, now: 100.1))
precondition(!stroke.continues(x: 0.5, y: 0.5, frame: frame.insetBy(dx: 1, dy: 0), now: 100.1))
precondition(!stroke.continues(x: 0.5, y: 0.5, frame: frame, now: 99))
print("scoped-scroll: ok")
