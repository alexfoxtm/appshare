// StreamZoom (iOSClient/StreamZoom.swift) on its own: the picture's pinch zoom (issue #65; Noah's
// decisions of 2026-10-19 and 2026-10-20) and who a stroke on the picture belongs to.
//   - The zoom: 1× to 5× (never more, never less), a step of a pinch keeping the point of the picture
//     under the fingers' last midpoint under their midpoint now, the zoomed picture always covering its
//     pane, 1× the whole picture centred, a slight pinch out never back to 1×, the lift's settle only
//     within 2 % of the whole, a pane of another size keeping the zoom and the point at its middle, and
//     the mapping a touch and a scroll go through (back to the picture at 1×), with its inverse.
//   - The stroke: one finger the Mac's; two at 1× the Mac's scroll unless they pinch first (their
//     spacing more than their midpoint); any two on a zoomed picture the picture's; a decided stroke
//     keeping its owner to its last finger (no scroll from a pinch's fingers when one lifts, no zoom from
//     a scroll's when they spread); three fingers the gesture's, the picture back as the stroke found it.
//   - A shared window over a docked keyboard (with StreamFit.swift): a lift a roundoff from 1× is 1×; the centred cover a stroke leaves stays under the fingers and after the lift, until a pinch ends where the field would put it.
//   - 20,000 random strokes against the invariants.
//   swiftc -O iOSClient/StreamZoom.swift iOSClient/StreamFit.swift Tests/checks/stream-zoom/main.swift -o .build/checks/stream-zoom/check && .build/checks/stream-zoom/check
import CoreGraphics
import Foundation

typealias Z = StreamZoom
typealias S = StreamZoom.Stroke
var fails = 0, passes = 0
func check(_ name: String, _ ok: Bool) { if ok { passes += 1; print("ok   \(name)") } else { fails += 1; print("FAIL \(name)") } }
func near(_ a: CGFloat, _ b: CGFloat, _ tolerance: CGFloat = 0.001) -> Bool { abs(a - b) <= tolerance }
func near(_ a: CGPoint, _ b: CGPoint, _ tolerance: CGFloat = 0.001) -> Bool { near(a.x, b.x, tolerance) && near(a.y, b.y, tolerance) }
func str(_ z: Z) -> String { String(format: "%.3f× (%.2f, %.2f)", z.scale, z.offset.width, z.offset.height) }
func str(_ p: CGPoint) -> String { String(format: "(%.2f, %.2f)", p.x, p.y) }

/// The zoomed picture covers the pane: its top-left corner at or above and left of the pane's, its
/// bottom-right at or below and right of the pane's.
func covers(_ z: Z, _ size: CGSize) -> Bool {
    let tl = z.zoomedPoint(.zero, in: size), br = z.zoomedPoint(CGPoint(x: size.width, y: size.height), in: size)
    return tl.x <= 0.001 && tl.y <= 0.001 && br.x >= size.width - 0.001 && br.y >= size.height - 0.001
}
func inRange(_ z: Z) -> Bool { z.scale >= Z.minScale && z.scale <= Z.maxScale }
func zoomed(_ factor: CGFloat, at p: CGPoint, in size: CGSize) -> Z {
    var z = Z()
    z.pinch(factor: factor, from: p, to: p, in: size)
    return z
}

// MARK: - The zoom: the PR's own checks (addhumal, #196)

let box = CGSize(width: 400, height: 300)
var z = Z()
check("1×, no offset and not zoomed to begin with", z.scale == 1 && z.offset == .zero && !z.isZoomed)
z.pinch(factor: 2.0, from: CGPoint(x: 200, y: 150), to: CGPoint(x: 200, y: 150), in: box)
check("2× at the pane's middle: no offset, zoomed", near(z.scale, 2) && near(z.offset.width, 0) && near(z.offset.height, 0) && z.isZoomed)
z.pinch(factor: 0.75, from: CGPoint(x: 200, y: 150), to: CGPoint(x: 200, y: 150), in: box)
check("a slight pinch out, 2× to 1.5×, stays at 1.5× (no snap back to the whole picture)", near(z.scale, 1.5) && z.isZoomed)
z.pinch(factor: 0.5, from: CGPoint(x: 100, y: 80), to: CGPoint(x: 100, y: 80), in: box)
check("a pinch all the way out: 1×, no offset", z.scale == 1 && z.offset == .zero && !z.isZoomed)
z.pinch(factor: 10, from: CGPoint(x: 200, y: 150), to: CGPoint(x: 200, y: 150), in: box)
check("at most 5×", z.scale == Z.maxScale && Z.maxScale == 5)
z.reset()
check("reset: 1×, no offset", z.scale == 1 && z.offset == .zero && !z.isZoomed)
var zMid = zoomed(2, at: CGPoint(x: 150, y: 120), in: box)
check("2× about (150, 120): that point of the picture stays under it, offset (50, 30)",
      near(zMid.unzoomedPoint(CGPoint(x: 150, y: 120), in: box), CGPoint(x: 150, y: 120))
      && near(zMid.offset.width, 50) && near(zMid.offset.height, 30))
zMid.pinch(factor: 1, from: CGPoint(x: 150, y: 120), to: CGPoint(x: 170, y: 130), in: box)
check("the midpoint moving 20, 10 moves the picture with it", near(zMid.offset.width, 70) && near(zMid.offset.height, 40))
zMid.pinch(factor: 1, from: .zero, to: CGPoint(x: 1000, y: -1000), in: box)
check("the offset kept within ±size·(scale − 1)/2: (200, −150) at 2× in 400×300",
      near(zMid.offset.width, 200) && near(zMid.offset.height, -150))
let d = zMid.unzoomedDelta(CGPoint(x: 40, y: -20))
check("a scroll's movement at 2× is half as far in the picture at 1×", near(d.x, 20) && near(d.y, -10))

// MARK: - The zoom: the scale's range and the whole picture

do {
    let size = CGSize(width: 1000, height: 650)
    var a = zoomed(3, at: CGPoint(x: 700, y: 200), in: size)
    check("3× about (700, 200)", near(a.scale, 3))
    a.pinch(factor: 0.9, from: CGPoint(x: 700, y: 200), to: CGPoint(x: 700, y: 200), in: size)
    check("3× pinched out by a tenth: 2.7×, not the whole picture", near(a.scale, 2.7) && a.isZoomed)
    a.pinch(factor: 0.4, from: CGPoint(x: 700, y: 200), to: CGPoint(x: 700, y: 200), in: size)
    check("2.7× pinched out to 1.08×: still zoomed (only all the way out is the whole picture)", near(a.scale, 1.08) && a.isZoomed)
    a.settle()
    check("the lift at 1.08×: 1.08× (above 1.02)", near(a.scale, 1.08) && a.isZoomed)
    a.pinch(factor: 1.015 / 1.08, from: CGPoint(x: 700, y: 200), to: CGPoint(x: 700, y: 200), in: size)
    check("pinched to 1.015×: zoomed while the fingers are down", near(a.scale, 1.015) && a.isZoomed)
    a.settle()
    check("the lift at 1.015×: the whole picture, centred (within 2 % of it)", a.scale == 1 && a.offset == .zero && !a.isZoomed)
    var b = zoomed(1.02, at: CGPoint(x: 100, y: 100), in: size)
    b.settle()
    check("the lift at exactly 1.02×: stays (the band is under 1.02)", near(b.scale, 1.02) && b.isZoomed)
    var c = zoomed(4, at: CGPoint(x: 900, y: 600), in: size)
    c.pinch(factor: 0.2, from: CGPoint(x: 10, y: 10), to: CGPoint(x: 990, y: 640), in: size)
    check("4× pinched past 1× (to 0.8×): the whole picture, centred, wherever the midpoint went", c.scale == 1 && c.offset == .zero)
    var e = zoomed(4, at: CGPoint(x: 500, y: 300), in: size)
    e.pinch(factor: 1.0002 / 4, from: CGPoint(x: 500, y: 300), to: CGPoint(x: 500, y: 300), in: size)
    check("4× pinched to within a thousandth of 1×: the whole picture", e.scale == 1 && e.offset == .zero)
    var f = zoomed(2, at: CGPoint(x: 500, y: 300), in: size)
    f.pinch(factor: 4, from: CGPoint(x: 500, y: 300), to: CGPoint(x: 500, y: 300), in: size)
    check("2× spread by 4: 5× (capped), not 8×", f.scale == 5)
    f.pinch(factor: 3, from: CGPoint(x: 500, y: 300), to: CGPoint(x: 520, y: 300), in: size)
    check("at 5× a spread moves the picture with the midpoint and scales nothing", f.scale == 5 && near(f.offset.width, 20))
    var g = Z()
    g.pinch(factor: 0.5, from: CGPoint(x: 500, y: 300), to: CGPoint(x: 600, y: 300), in: size)
    check("at 1× a pinch in does nothing (no smaller than the whole picture)", g.scale == 1 && g.offset == .zero)
    var h = Z()
    h.pinch(factor: 2, from: CGPoint(x: 1, y: 1), to: CGPoint(x: 1, y: 1), in: .zero)
    h.pinch(factor: 0, from: CGPoint(x: 1, y: 1), to: CGPoint(x: 1, y: 1), in: size)
    h.pinch(factor: .infinity, from: CGPoint(x: 1, y: 1), to: CGPoint(x: 1, y: 1), in: size)
    h.pinch(factor: -2, from: CGPoint(x: 1, y: 1), to: CGPoint(x: 1, y: 1), in: size)
    check("no pane, a factor of 0, ∞ or below 0: nothing", h == Z())
    var i = zoomed(2.5, at: CGPoint(x: 300, y: 260), in: size)
    i.reset()
    check("reset from 2.5×: the whole picture", i.scale == 1 && i.offset == .zero)
}

// MARK: - The zoom: the mapping

do {
    let size = CGSize(width: 1000, height: 650)
    let one = Z()
    check("at 1× a touch is where it is", one.unzoomedPoint(CGPoint(x: 123, y: 456), in: size) == CGPoint(x: 123, y: 456)
          && one.zoomedPoint(CGPoint(x: 123, y: 456), in: size) == CGPoint(x: 123, y: 456))
    check("at 1× a scroll moves as far", one.unzoomedDelta(CGPoint(x: 7, y: -9)) == CGPoint(x: 7, y: -9))
    check("at 1× the whole pane shows", one.visibleRect(in: size) == CGRect(origin: .zero, size: size))
    let a = zoomed(2.5, at: CGPoint(x: 300, y: 260), in: size)
    // A point u of the picture at 1× shows at c + s(u − c) + o.
    let u = CGPoint(x: 420, y: 330)
    let shown = CGPoint(x: 500 + 2.5 * (420 - 500) + a.offset.width, y: 325 + 2.5 * (330 - 325) + a.offset.height)
    check("zoomedPoint: c + scale·(u − c) + offset (scaleEffect about the middle, then offset)", near(a.zoomedPoint(u, in: size), shown))
    check("unzoomedPoint is its inverse", near(a.unzoomedPoint(shown, in: size), u))
    check("the pinch's point (300, 260) shows where it was", near(a.zoomedPoint(CGPoint(x: 300, y: 260), in: size), CGPoint(x: 300, y: 260)))
    let v = a.visibleRect(in: size)
    check("what shows at 2.5×: 400×260 of the picture, from the point under the pane's top-left",
          near(v.width, 400) && near(v.height, 260) && near(v.origin, a.unzoomedPoint(.zero, in: size)))
    check("the visible part's far corner is under the pane's", near(a.zoomedPoint(CGPoint(x: v.maxX, y: v.maxY), in: size), CGPoint(x: 1000, y: 650)))
    check("a scroll at 2.5× moves the picture at 1× by its movement ÷ 2.5", near(a.unzoomedDelta(CGPoint(x: 25, y: -50)), CGPoint(x: 10, y: -20)))
    // Follow the Pointer's pad step: on, undone by the zoom; off, the finger's.
    let padStep = CGPoint(x: 25, y: -50)
    check("the pad's step at 1× is the finger's, on or off",
          Z.padStep(padStep, zoom: one, on: true) == padStep && Z.padStep(padStep, zoom: one, on: false) == padStep)
    check("on, the pad's step at 2.5× is undone by the zoom", near(Z.padStep(padStep, zoom: a, on: true), CGPoint(x: 10, y: -20)))
    check("off, the pad's step is the finger's whatever the zoom", Z.padStep(padStep, zoom: a, on: false) == padStep)
    // What the person sees: the pointer on the zoomed picture travels as far as the finger.
    let onScreen = Z.padStep(padStep, zoom: a, on: true)
    check("on, the pointer on screen moves as far as the finger", near(CGPoint(x: onScreen.x * a.shownScale, y: onScreen.y * a.shownScale), padStep))
    // Over many zooms: the round trip, coverage, the visible part inside the picture.
    var rng = SystemRandomNumberGenerator()
    var roundTrip = true, cover = true, visible = true
    for _ in 0..<5000 {
        let w = CGFloat.random(in: 200...1400, using: &rng), h = CGFloat.random(in: 150...1000, using: &rng)
        let s = CGSize(width: w, height: h)
        var z = Z()
        for _ in 0..<Int.random(in: 1...5, using: &rng) {
            z.pinch(factor: CGFloat.random(in: 0.5...2.5, using: &rng),
                    from: CGPoint(x: .random(in: -50...w + 50, using: &rng), y: .random(in: -50...h + 50, using: &rng)),
                    to: CGPoint(x: .random(in: -50...w + 50, using: &rng), y: .random(in: -50...h + 50, using: &rng)), in: s)
        }
        let p = CGPoint(x: .random(in: 0...w, using: &rng), y: .random(in: 0...h, using: &rng))
        if !near(z.zoomedPoint(z.unzoomedPoint(p, in: s), in: s), p, 0.01) || !near(z.unzoomedPoint(z.zoomedPoint(p, in: s), in: s), p, 0.01) { roundTrip = false }
        if !covers(z, s) || !inRange(z) { cover = false }
        let r = z.visibleRect(in: s)
        if r.minX < -0.01 || r.minY < -0.01 || r.maxX > w + 0.01 || r.maxY > h + 0.01 { visible = false }
    }
    check("5,000 random zooms: unzoomedPoint and zoomedPoint undo each other", roundTrip)
    check("5,000 random zooms: 1× to 5×, and the zoomed picture covers its pane", cover)
    check("5,000 random zooms: what shows is inside the picture", visible)
}

// MARK: - The zoom: the anchor

do {
    let size = CGSize(width: 1000, height: 650)
    var rng = SystemRandomNumberGenerator()
    var anchored = true, clampedOnlyAtEdges = true
    for _ in 0..<5000 {
        var z = zoomed(CGFloat.random(in: 1.2...4, using: &rng), at: CGPoint(x: .random(in: 0...1000, using: &rng), y: .random(in: 0...650, using: &rng)), in: size)
        let from = CGPoint(x: .random(in: 0...1000, using: &rng), y: .random(in: 0...650, using: &rng))
        let to = CGPoint(x: from.x + .random(in: -30...30, using: &rng), y: from.y + .random(in: -30...30, using: &rng))
        let under = z.unzoomedPoint(from, in: size)
        let was = z
        z.pinch(factor: CGFloat.random(in: 0.8...1.25, using: &rng), from: from, to: to, in: size)
        let maxX = size.width * (z.scale - 1) / 2, maxY = size.height * (z.scale - 1) / 2
        let atEdge = near(abs(z.offset.width), maxX, 0.01) || near(abs(z.offset.height), maxY, 0.01)
        if !z.isZoomed { continue }
        if !atEdge && !near(z.zoomedPoint(under, in: size), to, 0.01) { anchored = false; print("  anchor: \(str(was)) \(str(from))→\(str(to)) gives \(str(z))") }
        if atEdge && near(z.zoomedPoint(under, in: size), to, 0.01) == false {
            // At an edge only the clamped axis may miss.
            let shown = z.zoomedPoint(under, in: size)
            let xOK = near(shown.x, to.x, 0.01) || near(abs(z.offset.width), maxX, 0.01)
            let yOK = near(shown.y, to.y, 0.01) || near(abs(z.offset.height), maxY, 0.01)
            if !(xOK && yOK) { clampedOnlyAtEdges = false }
        }
    }
    check("5,000 pinch steps: the point under the last midpoint is under the midpoint now (Photos' anchor)", anchored)
    check("5,000 pinch steps: where it is not, only an axis held at the pane's edge misses", clampedOnlyAtEdges)
}

// MARK: - The zoom: another pane

do {
    let landscape = CGSize(width: 1000, height: 650), portrait = CGSize(width: 690, height: 450)
    var a = zoomed(2.5, at: CGPoint(x: 300, y: 200), in: landscape)
    let middle = a.unzoomedPoint(CGPoint(x: 500, y: 325), in: landscape)
    let fraction = CGPoint(x: middle.x / landscape.width, y: middle.y / landscape.height)
    a.resized(to: portrait)
    let now = a.unzoomedPoint(CGPoint(x: 345, y: 225), in: portrait)
    check("a turn keeps 2.5×", near(a.scale, 2.5))
    check("a turn keeps the point of the picture at the pane's middle (as a fraction of the pane)",
          near(CGPoint(x: now.x / portrait.width, y: now.y / portrait.height), fraction))
    check("a turn's zoom covers the new pane", covers(a, portrait) && a.pane == portrait)
    a.resized(to: landscape)
    check("and back: the zoom it had", near(a.scale, 2.5) && near(a.offset.width, zoomed(2.5, at: CGPoint(x: 300, y: 200), in: landscape).offset.width)
          && near(a.offset.height, zoomed(2.5, at: CGPoint(x: 300, y: 200), in: landscape).offset.height))
    var b = Z()
    b.resized(to: portrait)
    check("at 1× a new pane is only remembered", b.scale == 1 && b.offset == .zero && b.pane == portrait)
    var c = zoomed(3, at: CGPoint(x: 900, y: 600), in: landscape)
    let was = c
    c.resized(to: .zero)
    c.resized(to: CGSize(width: -10, height: 40))
    check("a pane of no size changes nothing", c == was)
    c.resized(to: landscape)
    check("the same pane again changes nothing", c == was)
    var rng = SystemRandomNumberGenerator()
    var ok = true
    for _ in 0..<5000 {
        let s1 = CGSize(width: .random(in: 200...1400, using: &rng), height: .random(in: 150...1000, using: &rng))
        let s2 = CGSize(width: .random(in: 200...1400, using: &rng), height: .random(in: 150...1000, using: &rng))
        var z = zoomed(.random(in: 1.05...5, using: &rng), at: CGPoint(x: .random(in: 0...s1.width, using: &rng), y: .random(in: 0...s1.height, using: &rng)), in: s1)
        let m1 = z.unzoomedPoint(CGPoint(x: s1.width / 2, y: s1.height / 2), in: s1)
        let scale = z.scale
        z.resized(to: s2)
        let m2 = z.unzoomedPoint(CGPoint(x: s2.width / 2, y: s2.height / 2), in: s2)
        if !covers(z, s2) || !near(z.scale, scale) || !near(m2.x / s2.width, m1.x / s1.width, 0.0001) || !near(m2.y / s2.height, m1.y / s1.height, 0.0001) { ok = false }
    }
    check("5,000 panes of other sizes: the scale, the middle's point and the cover kept", ok)
}

// MARK: - The stroke: one finger

/// A stroke, step by step, against a zoom: what the input view does with the stroke observer's touches.
struct Rig {
    var zoom: Z
    var stroke = S()
    var size: CGSize
    /// The finger pan scrolls the Mac (it began while the stroke was the Mac's): what the input view sends.
    var scrolling = false
    var panBegun = false
    init(_ zoom: Z = Z(), size: CGSize = CGSize(width: 1000, height: 650)) { self.zoom = zoom; self.size = size }
    mutating func down(_ id: Int, _ x: CGFloat, _ y: CGFloat) { stroke.down(id, at: CGPoint(x: x, y: y), zoom: zoom) }
    /// One finger moves (a touch event with only its move).
    mutating func move(_ id: Int, _ x: CGFloat, _ y: CGFloat) { stroke.moved([id: CGPoint(x: x, y: y)], zoom: &zoom, in: size) }
    /// Fingers move in one touch event, as UIKit delivers them together.
    mutating func moves(_ m: [Int: (CGFloat, CGFloat)]) { stroke.moved(m.mapValues { CGPoint(x: $0.0, y: $0.1) }, zoom: &zoom, in: size) }
    mutating func up(_ id: Int) { stroke.up(id, zoom: &zoom) }
    /// UIKit's pan begins: the input view asks the rule once.
    mutating func pan() {
        guard !panBegun else { return }
        panBegun = true
        stroke.panBegan()
        scrolling = stroke.scrollsMac
    }
    mutating func silence() { stroke.silenced(zoom: &zoom) }
}

do {
    var r = Rig()
    r.down(0, 500, 300)
    check("one finger down: undecided", r.stroke.owner == .undecided)
    r.move(0, 505, 300); r.move(0, 512, 300); r.pan(); r.move(0, 560, 300)
    check("one finger's pan: the Mac's scroll", r.stroke.owner == .mac && r.scrolling && r.zoom == Z())
    r.up(0)
    check("its lift: the stroke over", r.stroke.owner == .none && r.stroke.fingers == 0)
    var s = Rig(zoomed(3, at: CGPoint(x: 300, y: 300), in: CGSize(width: 1000, height: 650)))
    let was = s.zoom
    s.down(0, 500, 300); s.move(0, 520, 300); s.pan(); s.move(0, 600, 340); s.up(0)
    check("one finger on a zoomed picture: the Mac's scroll, the picture as it was", s.scrolling && s.zoom == was)
    var t = Rig()
    t.down(0, 500, 300); t.up(0)
    check("a tap: undecided to the end, nothing zoomed", t.zoom == Z() && t.stroke.owner == .none)
}

// MARK: - The stroke: two fingers at 1×

do {
    // Two fingers scrolling up in parallel, 80 pt apart: the pan begins at UIKit's hysteresis (10 pt).
    var r = Rig()
    r.down(0, 460, 400); r.down(1, 540, 400)
    check("two fingers down at 1×: undecided", r.stroke.owner == .undecided)
    for k in 1...3 { r.moves([0: (460, 400 - CGFloat(k) * 4), 1: (540, 400 - CGFloat(k) * 4)]) }
    r.pan()
    for k in 4...30 { r.moves([0: (460, 400 - CGFloat(k) * 4), 1: (540, 400 - CGFloat(k) * 4)]) }
    check("two fingers scrolling in parallel: the Mac's scroll, nothing zoomed", r.scrolling && r.stroke.owner == .mac && r.zoom == Z())
    // The same with the fingers drifting 4 pt apart by the pan's start and 30 by the end.
    var s = Rig()
    s.down(0, 460, 400); s.down(1, 540, 400)
    for k in 1...3 { s.moves([0: (460 - CGFloat(k) * 0.66, 400 - CGFloat(k) * 4), 1: (540 + CGFloat(k) * 0.66, 400 - CGFloat(k) * 4)]) }
    s.pan()
    for k in 4...30 { s.moves([0: (460 - CGFloat(k) * 0.5, 400 - CGFloat(k) * 4), 1: (540 + CGFloat(k) * 0.5, 400 - CGFloat(k) * 4)]) }
    check("a two-finger scroll whose fingers drift apart: still the Mac's scroll, nothing zoomed (it never turns into a zoom)",
          s.scrolling && s.stroke.owner == .mac && s.zoom == Z())
    s.up(0); s.up(1)
    check("its lift: over, 1×", s.stroke.owner == .none && s.zoom == Z())
}

do {
    // A spread about a still midpoint: 60 pt apart to 150, in steps of 6 pt each side.
    var r = Rig()
    r.down(0, 470, 300); r.down(1, 530, 300)
    r.moves([0: (466, 300), 1: (534, 300)])
    check("a spread of 8 pt: undecided still", r.stroke.owner == .undecided && r.zoom == Z())
    r.moves([0: (463, 300), 1: (537, 300)])
    check("a spread of 14 pt about a still midpoint: the picture's", r.stroke.owner == .picture && !r.stroke.scrollsMac)
    check("caught up from where the fingers landed: 74 ÷ 60 (the point under them stays under them)", near(r.zoom.scale, 74.0 / 60.0))
    for x in stride(from: 460, through: 425, by: -5) { r.moves([0: (CGFloat(x), 300), 1: (CGFloat(1000 - x), 300)]) }
    r.pan()
    check("a pan that begins later changes nothing: the picture's", r.stroke.owner == .picture && !r.scrolling)
    check("150 ÷ 60 apart: 2.5×", near(r.zoom.scale, 2.5))
    check("about the midpoint (500, 300): no offset but the pane's middle's", near(r.zoom.unzoomedPoint(CGPoint(x: 500, y: 300), in: r.size), CGPoint(x: 500, y: 300)))
    r.up(0)
    check("one finger of the pinch lifts: the picture where it is, still the picture's", near(r.zoom.scale, 2.5) && r.stroke.owner == .picture)
    let held = r.zoom
    for k in 1...20 { r.move(1, 575 + CGFloat(k) * 10, 300 + CGFloat(k) * 5) }
    check("the other finger moving on: nothing zoomed or moved, nothing for the Mac (no stray scroll)", r.zoom == held && !r.scrolling)
    r.up(1)
    check("the last lift: over, 2.5× kept", r.stroke.owner == .none && near(r.zoom.scale, 2.5))
}

do {
    // A pinch led by one finger: the thumb still at (500, 400), the finger from (500, 340) up to (500, 160).
    var r = Rig()
    r.down(0, 500, 400); r.down(1, 500, 340)
    let under = r.zoom.unzoomedPoint(CGPoint(x: 500, y: 370), in: r.size)
    r.move(1, 500, 330)
    r.pan()   // its midpoint moved 5: UIKit's pan would not begin yet, but if it did: the spacing moved more
    check("a pinch led by one finger, its pan begun at once: the picture's (spacing 10 > midpoint 5)", r.stroke.owner == .picture && !r.scrolling)
    for y in stride(from: 320, through: 160, by: -10) { r.move(1, 500, CGFloat(y)) }
    check("led by one finger, 60 to 240 apart: 4×", near(r.zoom.scale, 4))
    // The midpoint went from (500, 370) to (500, 280): the point of the picture under the first is under the last.
    check("the picture's point under where the fingers landed is under their midpoint now", near(r.zoom.zoomedPoint(under, in: r.size), CGPoint(x: 500, y: 280), 0.01))
    r.up(0); r.up(1)
}

do {
    // A fast flick: the first touch event already moves the midpoint 30 pt and the spacing 15 (UIKit's pan
    // begins in that event, before or after the observer has seen it): the Mac's, never a zoom.
    var r = Rig()
    r.down(0, 460, 400); r.down(1, 540, 400)
    r.moves([0: (452.5, 370), 1: (547.5, 370)])
    check("a flick's first event, the midpoint 30 and the spacing 15: undecided (more travel than spacing)", r.stroke.owner == .undecided && r.zoom == Z())
    r.pan()
    for k in 1...6 { r.moves([0: (452.5, 370 - CGFloat(k) * 30), 1: (547.5, 370 - CGFloat(k) * 30)]) }
    check("then its pan: the Mac's scroll, nothing zoomed", r.scrolling && r.stroke.owner == .mac && r.zoom == Z())
    var s = Rig()
    s.down(0, 460, 400); s.down(1, 540, 400)
    s.pan()   // its pan's start seen before the event's move
    s.moves([0: (452.5, 370), 1: (547.5, 370)])
    check("the same with the pan's start seen first: the Mac's", s.scrolling && s.zoom == Z())
}

do {
    // A pinch whose fingers moved, then a third finger (not a gesture: they had moved), then one of the
    // pair lifts: the two left take the pinch over.
    var r = Rig()
    r.down(0, 450, 300); r.down(1, 550, 300)
    r.moves([0: (420, 300), 1: (580, 300)])
    check("a pinch: the picture's, 1.6×", r.stroke.owner == .picture && near(r.zoom.scale, 1.6))
    r.down(2, 500, 450)
    r.moves([0: (410, 300), 1: (590, 300), 2: (500, 460)])
    check("a third finger after they moved: ignored, the first two carry on (1.8×)", near(r.zoom.scale, 1.8))
    r.up(0)
    let held = r.zoom
    check("one of the pair lifts: no jump", r.zoom == held && r.stroke.owner == .picture)
    r.moves([1: (590, 300), 2: (500, 520)])
    check("the two left down take the pinch over from where they are", r.zoom.scale > held.scale)
}

do {
    // A tie at the pan's start: one finger 5 pt along, the other 15 (spacing 10, midpoint 10): the Mac's.
    var r = Rig()
    r.down(0, 400, 300); r.down(1, 500, 300)
    r.moves([0: (405, 300), 1: (515, 300)])
    r.pan()
    check("spacing and midpoint both 10 when the pan begins: the Mac's (a tie, as before the zoom)", r.stroke.owner == .mac && r.scrolling)
    var s = Rig()
    s.down(0, 400, 300); s.down(1, 500, 300)
    s.moves([0: (405, 300), 1: (516, 300)])
    s.pan()
    check("spacing 11, midpoint 10.5: the picture's", s.stroke.owner == .picture && !s.scrolling)
}

do {
    // A pinch in at 1×: the picture's stroke, the picture stays whole.
    var r = Rig()
    r.down(0, 400, 300); r.down(1, 600, 300)
    for k in 1...10 { r.moves([0: (400 + CGFloat(k) * 8, 300), 1: (600 - CGFloat(k) * 8, 300)]) }
    check("a pinch in at 1×: the picture's, still the whole picture", r.stroke.owner == .picture && r.zoom.scale == 1 && r.zoom.offset == .zero)
    r.up(0); r.up(1)
    check("its lift: 1×", r.zoom.scale == 1 && r.zoom.offset == .zero)
}

do {
    // One finger scrolling, then a second lands and both spread: a scroll to the end, never a zoom.
    var r = Rig()
    r.down(0, 500, 300)
    for k in 1...4 { r.move(0, 500, 300 - CGFloat(k) * 5) }
    r.pan()
    r.down(1, 600, 280)
    for k in 1...20 { r.moves([0: (500 - CGFloat(k) * 6, 280), 1: (600 + CGFloat(k) * 6, 280)]) }
    check("a scroll that a second finger joins and spreads: the Mac's scroll, nothing zoomed", r.scrolling && r.stroke.owner == .mac && r.zoom == Z())
}

// MARK: - The stroke: two fingers on a zoomed picture

do {
    let size = CGSize(width: 1000, height: 650)
    var r = Rig(zoomed(2, at: CGPoint(x: 500, y: 325), in: size))
    r.down(0, 450, 300); r.down(1, 550, 300)
    check("two fingers on a zoomed picture: the picture's at once", r.stroke.owner == .picture && !r.stroke.scrollsMac)
    for k in 1...10 { r.moves([0: (450 + CGFloat(k) * 5, 300 + CGFloat(k) * 3), 1: (550 + CGFloat(k) * 5, 300 + CGFloat(k) * 3)]) }
    r.pan()
    check("moving them together moves the picture by as much: (50, 30)", near(r.zoom.offset.width, 50) && near(r.zoom.offset.height, 30) && near(r.zoom.scale, 2))
    check("and nothing goes to the Mac", !r.scrolling)
    for k in 11...200 { r.moves([0: (450 + CGFloat(k) * 5, 300 + 30), 1: (550 + CGFloat(k) * 5, 300 + 30)]) }
    check("the picture stops at the pane's edge: 500 at 2× in 1000", near(r.zoom.offset.width, 500) && covers(r.zoom, size))
    r.up(0); r.up(1)
    check("their lift: 2× kept", near(r.zoom.scale, 2))
    // Lifted and put back: the pinch carries on from where it is, no jump.
    var s = Rig(zoomed(2, at: CGPoint(x: 500, y: 325), in: size))
    s.down(0, 450, 300); s.down(1, 550, 300)
    s.moves([0: (440, 300), 1: (560, 300)])
    let mid = s.zoom
    s.up(1)
    s.down(2, 700, 400)
    check("one lifts and another lands: still the picture's, and no jump", s.stroke.owner == .picture && s.zoom == mid)
    s.move(2, 740, 400)
    check("the new pair carries on from where its fingers are", s.zoom.scale > mid.scale)
    // A zoomed picture's stroke that leaves it within 2 % of the whole: the whole one at the lift.
    var t = Rig(zoomed(1.5, at: CGPoint(x: 500, y: 325), in: size))
    t.down(0, 440, 300); t.down(1, 560, 300)   // 120 apart
    t.moves([0: (460.5, 300), 1: (539.5, 300)])  // 79 apart: 1.5 × 79 / 120 = 0.9875 → 1×; then spread to 1.01×
    t.moves([0: (460.5, 300), 1: (540.3, 300)])   // 79.8 apart: 1.0101×
    let during = t.zoom.scale
    t.up(0); t.up(1)
    check("a stroke that leaves the picture at \(String(format: "%.3f", during))×: the whole picture at its lift", during > 1 && during < 1.02 && t.zoom == Z(t.zoom.pane))
}

do {
    let size = CGSize(width: 1000, height: 650)
    let original = zoomed(2, at: CGPoint(x: 500, y: 325), in: size)
    var z = original, stroke = S()
    stroke.down(0, at: CGPoint(x: 450, y: 300), zoom: z, panZoomedPicture: false)
    stroke.down(1, at: CGPoint(x: 550, y: 300), zoom: z, panZoomedPicture: false)
    stroke.moved([0: CGPoint(x: 480, y: 320), 1: CGPoint(x: 580, y: 320)], zoom: &z, in: size)
    stroke.panBegan()
    check("a parallel two-finger stroke scrolls the shared window at 2× without moving the picture",
          stroke.scrollsMac && z == original)

    stroke.up(0, zoom: &z); stroke.up(1, zoom: &z)
    stroke.down(2, at: CGPoint(x: 450, y: 300), zoom: z, panZoomedPicture: false)
    stroke.down(3, at: CGPoint(x: 550, y: 300), zoom: z, panZoomedPicture: false)
    stroke.moved([2: CGPoint(x: 425, y: 300), 3: CGPoint(x: 575, y: 300)], zoom: &z, in: size)
    stroke.panBegan()
    stroke.up(2, zoom: &z)
    check("a pinch on the zoomed shared window stays local after one finger lifts",
          !stroke.scrollsMac && near(z.scale, 3))
}

extension StreamZoom {
    /// The whole picture in a pane of `size` (as `pane` remembers it).
    init(_ size: CGSize) {
        self.init()
        resized(to: size)
    }
}

// MARK: - The stroke: three fingers

do {
    let size = CGSize(width: 1000, height: 650)
    // Two fingers pinch, then a third lands before 24 pt (TrackpadGestures silences): back as it was.
    let start = zoomed(1.5, at: CGPoint(x: 400, y: 300), in: size)
    var r = Rig(start)
    r.down(0, 450, 300); r.down(1, 550, 300)
    r.moves([0: (440, 300), 1: (560, 300)])
    check("a pinch moved the picture before the third finger", r.zoom != start)
    r.silence(); r.down(2, 500, 380)
    check("three fingers: the gesture's, the picture back as the stroke found it", r.stroke.owner == .gesture && r.zoom == start)
    r.moves([0: (400, 300), 1: (600, 300), 2: (500, 420)])
    r.pan()
    check("then nothing more zooms, and nothing for the Mac's scroll", r.zoom == start && !r.scrolling)
    r.up(0); r.up(1); r.up(2)
    check("their lift: over, the picture as it was", r.stroke.owner == .none && r.zoom == start)
    // Three fingers at once at 1×: nothing.
    var s = Rig()
    s.down(0, 400, 300); s.down(1, 500, 300); s.silence(); s.down(2, 600, 300)
    for k in 1...10 { s.moves([0: (400 - CGFloat(k) * 5, 300), 1: (500, 300 - CGFloat(k) * 5), 2: (600 + CGFloat(k) * 5, 300)]) }
    check("a three-finger spread at 1×: the gesture's, the picture whole", s.stroke.owner == .gesture && s.zoom == Z())
    // The zoom changed by something else meanwhile (another source): not put back.
    var t = Rig(start)
    t.down(0, 450, 300); t.down(1, 550, 300)
    t.moves([0: (430, 300), 1: (570, 300)])
    t.zoom.reset()   // StreamScreen: another source
    t.silence()
    check("a zoom changed meanwhile by something else is left as it is", t.zoom.scale == 1 && t.stroke.owner == .gesture)
}

// MARK: - The stroke: odd orders

do {
    var r = Rig()
    r.pan()
    check("a pan with no finger seen: the Mac's, as before the zoom, and no owner left behind", r.scrolling && r.stroke.owner == .none)
    r.down(0, 400, 300); r.down(1, 500, 300)
    check("the next stroke starts undecided", r.stroke.owner == .undecided)
    var s = Rig()
    s.down(0, 400, 300); s.down(1, 500, 300)
    s.up(0)
    s.move(1, 520, 300); s.move(1, 540, 300)
    s.pan()
    check("two down, one lifts before anything: the other's pan is the Mac's", s.scrolling && s.zoom == Z())
    var t = Rig()
    t.down(0, 400, 300); t.down(1, 500, 300)
    t.move(5, 900, 900)
    t.stroke.up(9, zoom: &t.zoom)
    check("a touch the stroke never saw changes nothing", t.stroke.owner == .undecided && t.stroke.fingers == 2)
    var u = Rig()
    u.down(0, 400, 300); u.down(1, 400.5, 300)
    u.move(1, 430, 300)
    check("two fingers on top of each other: no scale read from them", u.zoom == Z())
}

// MARK: - The stroke under Zoom on ‹Mac›: the Mac's own pinch and turn (PR #261; Stroke.Target)

/// A stroke as the input view feeds it under Pinch's Zoom on ‹Mac› (`Target.mac`): every call's steps for the
/// Mac collected in order, as the input view sends them after each call.
struct MacRig {
    var r: Rig
    let target: S.Target
    var steps: [S.MacStep] = []
    init(turns: Bool, zoom: Z = Z()) { r = Rig(zoom); target = .mac(turns: turns) }
    mutating func take() { steps += r.stroke.macSteps }
    mutating func down(_ id: Int, _ x: CGFloat, _ y: CGFloat) { r.stroke.down(id, at: CGPoint(x: x, y: y), zoom: r.zoom, target: target); take() }
    mutating func moves(_ m: [Int: (CGFloat, CGFloat)]) { r.moves(m); take() }
    mutating func up(_ id: Int) { r.up(id); take() }
    mutating func pan() { r.pan(); take() }
    mutating func silence() { r.silence(); take() }
    var magnify: [(S.MacStep.Phase, Double)] { steps.compactMap { if case .magnify(let p, let v) = $0 { return (p, v) }; return nil } }
    var rotate: [(S.MacStep.Phase, Double)] { steps.compactMap { if case .rotate(let p, let v) = $0 { return (p, v) }; return nil } }
    /// The pinch's changes multiplied: the spacing's ratio over the whole pinch.
    var scale: Double { magnify.filter { $0.0 == .changed }.reduce(1) { $0 * (1 + $1.1) } }
    /// The turn's changes added up, in the Mac's degrees.
    var degrees: Double { rotate.filter { $0.0 == .changed }.reduce(0) { $0 + $1.1 } }
}
func phases(_ s: [(S.MacStep.Phase, Double)]) -> [S.MacStep.Phase] { s.map(\.0) }
func nearD(_ a: Double, _ b: Double, _ tolerance: Double = 0.0005) -> Bool { abs(a - b) <= tolerance }
/// Two fingers `spacing` apart about `c`, at `angle` (radians, the pane's: clockwise on screen as it grows).
func pair(_ c: CGPoint, _ spacing: CGFloat, _ angle: CGFloat) -> [Int: (CGFloat, CGFloat)] {
    let dx = cos(angle) * spacing / 2, dy = sin(angle) * spacing / 2
    return [0: (c.x - dx, c.y - dy), 1: (c.x + dx, c.y + dy)]
}

do {
    check("a stroke's pinch is the picture's unless told (the default target)", S().target == .picture)
    // A spread about a still midpoint, 60 pt apart to 150: the Mac's pinch, the picture as it was.
    var m = MacRig(turns: false)
    m.down(0, 470, 300); m.down(1, 530, 300)
    m.moves([0: (466, 300), 1: (534, 300)])
    check("Zoom on Mac: a spread of 8 pt: undecided still, nothing for the Mac", m.r.stroke.owner == .undecided && m.steps.isEmpty)
    m.moves([0: (463, 300), 1: (537, 300)])
    check("Zoom on Mac: a spread of 14 pt about a still midpoint: the Mac's pinch, never the picture's", m.r.stroke.owner == .macPinch && !m.r.stroke.scrollsMac)
    check("Zoom on Mac: the pinch begins, then catches up from where the fingers landed (74 ÷ 60)",
          phases(m.magnify) == [.began, .changed] && m.magnify[0].1 == 0 && nearD(m.magnify[1].1, 74.0 / 60.0 - 1))
    check("Zoom on Mac: at the point between the fingers where they landed", m.r.stroke.macAt == CGPoint(x: 500, y: 300))
    check("Zoom on Mac: the picture untouched", m.r.zoom == Z())
    for x in stride(from: 460, through: 425, by: -5) { m.moves([0: (CGFloat(x), 300), 1: (CGFloat(1000 - x), 300)]) }
    check("Zoom on Mac: each step its own change, together the whole spread (150 ÷ 60)", nearD(m.scale, 150.0 / 60.0) && m.r.zoom == Z())
    check("Zoom on Mac: no turn with Rotate off", m.rotate.isEmpty)
    m.pan()
    check("Zoom on Mac: the pan beginning late changes nothing (the stroke is the pinch's: no scroll)", !m.r.scrolling && m.r.stroke.owner == .macPinch)
    m.up(0)
    check("Zoom on Mac: one of the pair lifting ends the pinch", phases(m.magnify).last == .ended && phases(m.magnify).filter { $0 == .ended }.count == 1)
    m.up(1)
    check("Zoom on Mac: the last lift: over, nothing more, the picture still whole",
          m.r.stroke.owner == .none && phases(m.magnify).filter { $0 == .ended }.count == 1 && m.r.zoom == Z() && m.r.stroke.macAt == nil)
    // A pinch in, the last step's lift ending it.
    var n = MacRig(turns: false)
    n.down(0, 400, 300); n.down(1, 600, 300)
    for k in 1...10 { n.moves([0: (400 + CGFloat(k) * 5, 300), 1: (600 - CGFloat(k) * 5, 300)]) }
    n.up(1); n.up(0)
    check("Zoom on Mac: a pinch in: smaller (100 ÷ 200), began…ended", nearD(n.scale, 0.5) && phases(n.magnify).first == .began && phases(n.magnify).last == .ended)
    check("Zoom on Mac: every change a number, none zero", n.magnify.filter { $0.0 == .changed }.allSatisfy { $0.1.isFinite && $0.1 != 0 })
}

do {
    // Two fingers scrolling in parallel: the Mac's scroll, as before, and nothing for its pinch.
    var m = MacRig(turns: true)
    m.down(0, 460, 400); m.down(1, 540, 400)
    for k in 1...3 { m.moves([0: (460, 400 - CGFloat(k) * 4), 1: (540, 400 - CGFloat(k) * 4)]) }
    m.pan()
    for k in 4...30 { m.moves([0: (460, 400 - CGFloat(k) * 4), 1: (540, 400 - CGFloat(k) * 4)]) }
    m.up(0); m.up(1)
    check("Zoom on Mac: two fingers scrolling in parallel: the Mac's scroll, no pinch, no turn", m.r.scrolling && m.steps.isEmpty)
    // The same with the fingers drifting apart, and turning a little, once it scrolls.
    var d = MacRig(turns: true)
    d.down(0, 460, 400); d.down(1, 540, 400)
    for k in 1...3 { d.moves([0: (460 - CGFloat(k) * 0.66, 400 - CGFloat(k) * 4), 1: (540 + CGFloat(k) * 0.66, 400 - CGFloat(k) * 4)]) }
    d.pan()
    for k in 4...30 { d.moves([0: (460 - CGFloat(k) * 0.5, 400 - CGFloat(k) * 4 + CGFloat(k) * 0.3), 1: (540 + CGFloat(k) * 0.5, 400 - CGFloat(k) * 4 - CGFloat(k) * 0.3)]) }
    check("Zoom on Mac: a scroll whose fingers drift apart and turn: still the Mac's scroll, never its pinch (one or the other)",
          d.r.scrolling && d.r.stroke.owner == .mac && d.steps.isEmpty)
    // One finger: the Mac's, as ever.
    var o = MacRig(turns: true)
    o.down(0, 500, 300); o.moves([0: (520, 300)]); o.pan(); o.moves([0: (600, 340)]); o.up(0)
    check("Zoom on Mac: one finger: the Mac's scroll, nothing for its pinch", o.r.scrolling && o.steps.isEmpty)
}

do {
    // A turn about a still midpoint, 100 pt apart, 2° a step clockwise on screen.
    let c = CGPoint(x: 500, y: 300)
    var off = MacRig(turns: false)
    off.down(0, 450, 300); off.down(1, 550, 300)
    for k in 1...30 { off.moves(pair(c, 100, CGFloat(k) * 2 * .pi / 180)) }
    check("Rotate off: a turn about a still midpoint stays undecided and sends nothing", off.r.stroke.owner == .undecided && off.steps.isEmpty)
    var on = MacRig(turns: true)
    on.down(0, 450, 300); on.down(1, 550, 300)
    for k in 1...6 { on.moves(pair(c, 100, CGFloat(k) * 2 * .pi / 180)) }
    check("Rotate on: 12° turned (each finger 10.5 pt round): undecided still", on.r.stroke.owner == .undecided && on.steps.isEmpty)
    on.moves(pair(c, 100, 14 * .pi / 180))
    check("Rotate on: 14° (12.2 pt round): the Mac's pinch, by its turn", on.r.stroke.owner == .macPinch && !on.r.stroke.scrollsMac)
    check("Rotate on: the turn begins and catches up: clockwise on screen is the Mac's negative, 14°",
          phases(on.rotate) == [.began, .changed] && nearD(on.rotate[1].1, -14, 0.001))
    check("Rotate on: a turn alone opens no pinch", on.magnify.isEmpty)
    for k in 8...45 { on.moves(pair(c, 100, CGFloat(k) * 2 * .pi / 180)) }
    check("Rotate on: the turn's changes add up to the whole turn, 90° clockwise: -90", nearD(on.degrees, -90, 0.001))
    on.up(0); on.up(1)
    check("Rotate on: the lift ends the turn once", phases(on.rotate).filter { $0 == .ended }.count == 1 && phases(on.rotate).last == .ended && on.r.zoom == Z())
    // A turn whose midpoint moves as the pan begins: the pan's start decides it by the turn too, with Rotate on.
    var t = MacRig(turns: true)
    t.down(0, 450, 300); t.down(1, 550, 300)
    t.moves(pair(CGPoint(x: 500, y: 290), 100, 12 * .pi / 180))   // each finger 10.5 pt round, the midpoint 10 up
    check("Rotate on: a turn of 10.5 pt moving 10: undecided as it moves", t.r.stroke.owner == .undecided)
    t.pan()
    check("Rotate on: the pan's start with the turn more than the midpoint moved: the Mac's pinch, no scroll", t.r.stroke.owner == .macPinch && !t.r.scrolling)
    var u = MacRig(turns: false)
    u.down(0, 450, 300); u.down(1, 550, 300)
    u.moves(pair(CGPoint(x: 500, y: 290), 100, 12 * .pi / 180))
    u.pan()
    check("Rotate off: the same stroke is the Mac's scroll", u.r.stroke.owner == .mac && u.r.scrolling && u.steps.isEmpty)
    // Counterclockwise on screen: the Mac's positive.
    var ccw = MacRig(turns: true)
    ccw.down(0, 450, 300); ccw.down(1, 550, 300)
    for k in 1...20 { ccw.moves(pair(c, 100, -CGFloat(k) * 2 * .pi / 180)) }
    check("Rotate on: counterclockwise on screen is the Mac's positive (40°)", nearD(ccw.degrees, 40, 0.001))
    // Across the pair's ±180°: the right finger first (id 0 on the right), turning through the left-pointing angle.
    var wrap = MacRig(turns: true)
    wrap.down(0, 550, 300); wrap.down(1, 450, 300)
    for k in 1...20 { wrap.moves([0: (c.x + 50 * cos(CGFloat(k) * 2 * .pi / 180), c.y + 50 * sin(CGFloat(k) * 2 * .pi / 180)),
                                  1: (c.x - 50 * cos(CGFloat(k) * 2 * .pi / 180), c.y - 50 * sin(CGFloat(k) * 2 * .pi / 180))]) }
    check("Rotate on: a pair whose angle crosses ±180° turns the short way: -40, every step small",
          nearD(wrap.degrees, -40, 0.001) && wrap.rotate.allSatisfy { abs($0.1) < 20 })
    // The other way across it: landed just past -180° (1° round), turning back through +180°.
    var back = MacRig(turns: true)
    func turnedTo(_ deg: CGFloat) -> [Int: (CGFloat, CGFloat)] {
        let a = deg * .pi / 180
        return [0: (c.x + 50 * cos(a), c.y + 50 * sin(a)), 1: (c.x - 50 * cos(a), c.y - 50 * sin(a))]
    }
    back.down(0, turnedTo(1)[0]!.0, turnedTo(1)[0]!.1); back.down(1, turnedTo(1)[1]!.0, turnedTo(1)[1]!.1)
    for k in 1...20 { back.moves(turnedTo(1 - CGFloat(k) * 2)) }
    check("Rotate on: the other way across ±180°: +40 (counterclockwise on screen), every step small",
          nearD(back.degrees, 40, 0.001) && back.rotate.allSatisfy { abs($0.1) < 20 })
    // (Not an infinite angle here: were its guard gone, the check itself would never end.)
    check("a turn between angles that are not numbers is none; a whole turn none; the short way round",
          S.turned(from: 0, to: .nan) == 0 && S.turned(from: .nan, to: 1) == 0
          && near(S.turned(from: 3, to: 3 + 2 * .pi), 0) && near(S.turned(from: 3.1, to: -3.1), 2 * .pi - 6.2))
}

do {
    // A pinch that turns as it spreads, Rotate on: both, each from where the pair landed, the pinch first in a step.
    let c = CGPoint(x: 500, y: 300)
    var m = MacRig(turns: true)
    m.down(0, 450, 300); m.down(1, 550, 300)
    for k in 1...20 { m.moves(pair(c, 100 + CGFloat(k) * 4, CGFloat(k) * 1.5 * .pi / 180)) }
    check("Rotate on, a spread that turns: the Mac's pinch, both open", m.r.stroke.owner == .macPinch && phases(m.magnify).first == .began && phases(m.rotate).first == .began)
    check("Rotate on, a spread that turns: the whole spread (180 ÷ 100) and the whole turn (-30°)", nearD(m.scale, 1.8) && nearD(m.degrees, -30, 0.001))
    let firstTurn = m.steps.firstIndex { if case .rotate = $0 { return true }; return false }!
    let firstPinch = m.steps.firstIndex { if case .magnify = $0 { return true }; return false }!
    check("Rotate on, a spread that turns: the pinch opened first (its 12 pt came first)", firstPinch < firstTurn)
    m.silence()
    check("three fingers: both end, the pinch first, and the picture as it was",
          Array(m.steps.suffix(2)) == [.magnify(.ended, amount: 0), .rotate(.ended, degrees: 0)] && m.r.stroke.owner == .gesture && m.r.zoom == Z())
    m.moves([0: (300, 300), 1: (700, 300)])
    m.up(0); m.up(1)
    check("three fingers: nothing more for the Mac, to the stroke's end", phases(m.magnify).filter { $0 == .ended }.count == 1 && phases(m.rotate).filter { $0 == .ended }.count == 1)
    // Rotate off, a spread that turns: the pinch, and no turn at all.
    var spreadOff = MacRig(turns: false)
    spreadOff.down(0, 450, 300); spreadOff.down(1, 550, 300)
    for k in 1...20 { spreadOff.moves(pair(c, 100 + CGFloat(k) * 4, CGFloat(k) * 1.5 * .pi / 180)) }
    check("Rotate off, a spread that turns: the pinch alone, no turn", !spreadOff.magnify.isEmpty && spreadOff.rotate.isEmpty)
    // Rotate on, a spread alone: no turn.
    var s = MacRig(turns: true)
    s.down(0, 450, 300); s.down(1, 550, 300)
    for k in 1...20 { s.moves([0: (450 - CGFloat(k) * 3, 300), 1: (550 + CGFloat(k) * 3, 300)]) }
    check("Rotate on, a spread alone: the pinch, no turn", !s.magnify.isEmpty && s.rotate.isEmpty)
}

do {
    // One of the pair lifts and another lands: the pinch ends, then begins afresh from the new pair's landing, at the
    // stroke's place.
    var m = MacRig(turns: false)
    m.down(0, 470, 300); m.down(1, 530, 300)
    m.moves([0: (460, 300), 1: (540, 300)])
    check("a new pair: the first pinch open", phases(m.magnify) == [.began, .changed])
    m.up(0)
    check("a new pair: its lift ends it", phases(m.magnify) == [.began, .changed, .ended])
    m.down(2, 300, 500)
    m.moves([1: (540, 300), 2: (300, 500)])
    check("a new pair: nothing until it pinches", phases(m.magnify).count == 3)
    m.moves([1: (560, 300), 2: (280, 500)])
    check("a new pair: it pinches: a new began and its catch-up, at the stroke's place",
          phases(m.magnify) == [.began, .changed, .ended, .began, .changed] && m.r.stroke.macAt == CGPoint(x: 500, y: 300))
    m.up(1); m.up(2)
    check("a new pair: the lift ends it: two of each", phases(m.magnify).filter { $0 == .began }.count == 2 && phases(m.magnify).filter { $0 == .ended }.count == 2)
    // A pinch whose midpoint moves as it begins: the pan's start decides it by the same rule.
    var p = MacRig(turns: false)
    p.down(0, 470, 300); p.down(1, 530, 300)
    p.moves([0: (461, 306), 1: (539, 306)])   // spacing +18, midpoint 6
    check("a pinch moving as it spreads: decided as it moves", p.r.stroke.owner == .macPinch)
    var q = MacRig(turns: false)
    q.down(0, 470, 300); q.down(1, 530, 300)
    q.moves([0: (464.5, 290), 1: (535.5, 290)])   // spacing +11, midpoint 10: undecided as it moves
    check("a pinch of 11 pt moving 10: undecided as it moves", q.r.stroke.owner == .undecided)
    q.pan()
    check("the pan's start with the spacing changed more than the midpoint moved: the Mac's pinch, no scroll, nothing sent yet (under 12 pt)",
          q.r.stroke.owner == .macPinch && !q.r.scrolling && q.steps.isEmpty)
    q.moves([0: (450, 290), 1: (550, 290)])
    check("…and it opens once it has pinched 12 pt", phases(q.magnify) == [.began, .changed] && nearD(q.scale, 100.0 / 60.0))
    // Zoom on Mac on a zoomed picture (the choice made while zoomed: StreamScreen undoes the zoom, but were it not):
    // two fingers are not the picture's at once, and nothing zooms.
    let start = zoomed(2, at: CGPoint(x: 300, y: 300), in: CGSize(width: 1000, height: 650))
    var z = MacRig(turns: false, zoom: start)
    z.down(0, 460, 400); z.down(1, 540, 400)
    check("Zoom on Mac on a zoomed picture: two fingers undecided, not the picture's", z.r.stroke.owner == .undecided)
    for k in 1...20 { z.moves([0: (460 - CGFloat(k) * 3, 400), 1: (540 + CGFloat(k) * 3, 400)]) }
    z.up(0); z.up(1)
    check("Zoom on Mac on a zoomed picture: the pinch is the Mac's and the zoom stays as it was", z.r.zoom == start && !z.magnify.isEmpty)
}

do {
    // 20,000 random strokes under Zoom on ‹Mac›, turns or not: the invariants of a stroke that sends the Mac's pinch.
    var rng = SystemRandomNumberGenerator()
    var ok1 = true, ok2 = true, ok3 = true, ok4 = true, ok5 = true, ok6 = true
    var pinched = 0, turned = 0, scrolled = 0
    for _ in 0..<20_000 {
        let turns = Bool.random(using: &rng)
        var m = MacRig(turns: turns)
        let fingers = Int.random(in: 1...3, using: &rng)
        let landed: [CGPoint] = (0..<fingers).map { _ in CGPoint(x: .random(in: 100...900, using: &rng), y: .random(in: 100...550, using: &rng)) }
        let dir = CGPoint(x: .random(in: -8...8, using: &rng), y: .random(in: -8...8, using: &rng))
        let spread = CGFloat.random(in: 0.9...1.1, using: &rng)
        let spin = CGFloat.random(in: -0.08...0.08, using: &rng)
        let kind = Int.random(in: 0...2, using: &rng)   // 0 parallel, 1 spread, 2 turn and spread
        for (i, p) in landed.enumerated() {
            if i == 2 { m.silence() }
            m.down(i, p.x, p.y)
        }
        let c = CGPoint(x: landed.map(\.x).reduce(0, +) / CGFloat(fingers), y: landed.map(\.y).reduce(0, +) / CGFloat(fingers))
        let steps = Int.random(in: 1...30, using: &rng)
        let lift = Int.random(in: 0...steps, using: &rng)
        var lifted: Set<Int> = []
        var positions = landed
        for step in 1...steps {
            if step == lift, fingers >= 2 { lifted.insert(0); m.up(0) }
            var event: [Int: (CGFloat, CGFloat)] = [:]
            for i in 0..<fingers where !lifted.contains(i) {
                let v = CGPoint(x: landed[i].x - c.x, y: landed[i].y - c.y)
                let a = spin * CGFloat(step), s = pow(spread, CGFloat(step))
                let p: CGPoint
                switch kind {
                case 0: p = CGPoint(x: landed[i].x + dir.x * CGFloat(step), y: landed[i].y + dir.y * CGFloat(step))
                case 1: p = CGPoint(x: c.x + v.x * s, y: c.y + v.y * s)
                default: p = CGPoint(x: c.x + (v.x * cos(a) - v.y * sin(a)) * s, y: c.y + (v.x * sin(a) + v.y * cos(a)) * s)
                }
                positions[i] = p
                event[i] = (p.x, p.y)
            }
            m.moves(event)
            let down = (0..<fingers).filter { !lifted.contains($0) }
            if !down.isEmpty {
                let now = CGPoint(x: down.map { positions[$0].x }.reduce(0, +) / CGFloat(down.count), y: down.map { positions[$0].y }.reduce(0, +) / CGFloat(down.count))
                let then = CGPoint(x: down.map { landed[$0].x }.reduce(0, +) / CGFloat(down.count), y: down.map { landed[$0].y }.reduce(0, +) / CGFloat(down.count))
                if hypot(now.x - then.x, now.y - then.y) >= 10 { m.pan() }
            }
            if m.r.stroke.owner == .picture { ok1 = false }
        }
        for i in 0..<fingers where !lifted.contains(i) { m.up(i) }
        // 1: never the picture's, and the picture never changes.
        if m.r.zoom != Z() { ok1 = false }
        // 2: a stroke is the Mac's scroll or its pinch, never both.
        if m.r.scrolling && !m.steps.isEmpty { ok2 = false }
        // 3: each of the two in order (began, changed…, ended), every began ended by the stroke's end.
        for list in [m.magnify, m.rotate] {
            var open = false
            for (phase, _) in list {
                switch phase {
                case .began: if open { ok3 = false }; open = true
                case .changed: if !open { ok3 = false }
                case .ended: if !open { ok3 = false }; open = false
                }
            }
            if open { ok3 = false }
        }
        // 4: no turn with Rotate off.
        if !turns && !m.rotate.isEmpty { ok4 = false }
        // 5: every value a number; a began and an ended carry 0.
        if !m.steps.allSatisfy({ s in
            switch s {
            case .magnify(let p, let v), .rotate(let p, let v): return v.isFinite && (p == .changed || v == 0)
            }
        }) { ok5 = false }
        // 6: three fingers send the Mac no pinch: whatever a third finger found open ends, and nothing begins after.
        if fingers == 3 && !m.steps.allSatisfy({ s in
            switch s { case .magnify(let p, _), .rotate(let p, _): return p != .began && p != .changed }
        }) { ok6 = false }
        if m.r.stroke.owner != .none { ok2 = false }
        if !m.magnify.isEmpty { pinched += 1 }
        if !m.rotate.isEmpty { turned += 1 }
        if m.r.scrolling { scrolled += 1 }
    }
    print("  (Zoom on Mac: \(pinched) strokes pinched, \(turned) turned, \(scrolled) the Mac's scroll)")
    check("20,000 random strokes under Zoom on Mac: never the picture's, the picture never changed", ok1)
    check("20,000 random strokes under Zoom on Mac: the Mac's scroll or its pinch, never both, and over at the last lift", ok2)
    check("20,000 random strokes under Zoom on Mac: each gesture began, changed…, ended, and ended by the stroke's end", ok3)
    check("20,000 random strokes under Zoom on Mac: no turn with Rotate off", ok4)
    check("20,000 random strokes under Zoom on Mac: every value a number, a began's and an ended's 0", ok5)
    check("20,000 random strokes under Zoom on Mac: three fingers (silenced before they move) send no pinch", ok6)
    check("20,000 random strokes under Zoom on Mac: some pinched, some turned, some scrolled", pinched > 1000 && turned > 500 && scrolled > 1000)
}

// MARK: - 20,000 random strokes

do {
    var rng = SystemRandomNumberGenerator()
    let size = CGSize(width: 1000, height: 650)
    var i1 = true, i2 = true, i3 = true, i4 = true, i5 = true, i6 = true, i7 = true
    var pinches = 0, scrolls = 0, gestures = 0
    for _ in 0..<20_000 {
        let start: Z = Bool.random(using: &rng) ? Z() : zoomed(.random(in: 1.1...5, using: &rng), at: CGPoint(x: .random(in: 0...1000, using: &rng), y: .random(in: 0...650, using: &rng)), in: size)
        var r = Rig(start)
        let fingers = Int.random(in: 1...3, using: &rng)
        let parallel = Bool.random(using: &rng)
        var positions: [CGPoint] = (0..<fingers).map { _ in CGPoint(x: .random(in: 100...900, using: &rng), y: .random(in: 100...550, using: &rng)) }
        let landed = positions
        let dir = CGPoint(x: .random(in: -8...8, using: &rng), y: .random(in: -8...8, using: &rng))
        let spread = CGFloat.random(in: 0.9...1.1, using: &rng)
        var owners: [S.Owner] = []
        for (i, p) in positions.enumerated() {
            if i == 2 { r.silence() }   // a third finger: TrackpadGestures silences (it landed before any moved 24 pt)
            r.down(i, p.x, p.y)
        }
        let steps = Int.random(in: 1...30, using: &rng)
        let lift = Int.random(in: 0...steps, using: &rng)
        var lifted: Set<Int> = []
        for step in 1...steps {
            let before = r.zoom, owner = r.stroke.owner
            if step == lift, fingers >= 2 { lifted.insert(0); r.up(0) }
            var event: [Int: (CGFloat, CGFloat)] = [:]
            for i in 0..<fingers where !lifted.contains(i) {
                let c = CGPoint(x: landed.map(\.x).reduce(0, +) / CGFloat(fingers), y: landed.map(\.y).reduce(0, +) / CGFloat(fingers))
                let target = parallel
                    ? CGPoint(x: landed[i].x + dir.x * CGFloat(step), y: landed[i].y + dir.y * CGFloat(step))
                    : CGPoint(x: c.x + (landed[i].x - c.x) * pow(spread, CGFloat(step)), y: c.y + (landed[i].y - c.y) * pow(spread, CGFloat(step)))
                positions[i] = target
                event[i] = (target.x, target.y)
            }
            r.moves(event)
            // UIKit's pan begins once the midpoint of the fingers down has moved 10 pt.
            let down = (0..<fingers).filter { !lifted.contains($0) }
            if !down.isEmpty {
                let now = CGPoint(x: down.map { positions[$0].x }.reduce(0, +) / CGFloat(down.count), y: down.map { positions[$0].y }.reduce(0, +) / CGFloat(down.count))
                let then = CGPoint(x: down.map { landed[$0].x }.reduce(0, +) / CGFloat(down.count), y: down.map { landed[$0].y }.reduce(0, +) / CGFloat(down.count))
                if hypot(now.x - then.x, now.y - then.y) >= 10 { r.pan() }
            }
            // I1: the zoom changes only while the picture owns the stroke.
            if r.zoom != before && !(owner == .picture || r.stroke.owner == .picture) { i1 = false }
            // I2: 1× to 5×, and the picture covers its pane.
            if !inRange(r.zoom) || !covers(r.zoom, size) { i2 = false }
            owners.append(r.stroke.owner)
        }
        // I3: a stroke the Mac's pan began in never zooms.
        if r.scrolling && r.zoom != start { i3 = false }
        // I4: a stroke three fingers took leaves the picture as it found it.
        if fingers == 3 && r.zoom != start { i4 = false }
        // I5: one finger never zooms.
        if fingers == 1 && (r.zoom != start || !r.scrolling && r.panBegun) { i5 = false }
        // I6: once the Mac's or the picture's, the stroke stays so (or goes to the gesture).
        var decided: S.Owner? = nil
        for o in owners where o == .mac || o == .picture || o == .gesture {
            if let d = decided, d != o, o != .gesture { i6 = false }
            decided = o
        }
        // I7: two fingers in parallel on the whole picture are never the picture's.
        if fingers == 2 && parallel && !start.isZoomed && owners.contains(.picture) { i7 = false }
        for i in 0..<fingers where !lifted.contains(i) { r.up(i) }
        if r.stroke.owner != .none { i6 = false }
        if owners.contains(.picture) { pinches += 1 }
        if r.scrolling { scrolls += 1 }
        if fingers == 3 { gestures += 1 }
    }
    print("  (\(pinches) strokes the picture's, \(scrolls) the Mac's scroll, \(gestures) three-finger)")
    check("20,000 random strokes: the zoom changes only while the picture owns the stroke", i1)
    check("20,000 random strokes: 1× to 5×, the picture covering its pane", i2)
    check("20,000 random strokes: a stroke the Mac's scroll began in never zooms", i3)
    check("20,000 random strokes: three fingers leave the picture as they found it", i4)
    check("20,000 random strokes: one finger never zooms and its pan is always the Mac's", i5)
    check("20,000 random strokes: a decided stroke keeps its owner to its last finger, and then it is over", i6)
    check("20,000 random strokes: two fingers in parallel on the whole picture are never the picture's", i7)
}

do {
    let size = CGSize(width: 200, height: 100)
    let center = CGPoint(x: 100, y: 50)
    let picture = CGRect(origin: .zero, size: size)
    var zoom = StreamZoom()
    zoom.pinch(factor: 2, from: center, to: center, in: size)
    zoom.followPointer(CGPoint(x: 0.85, y: 0.5), in: picture)
    check("following a trackpad pointer pans it to the edge margin without changing scale",
          near(zoom.scale, 2) && near(zoom.zoomedPoint(CGPoint(x: 170, y: 50), in: size), CGPoint(x: 164, y: 50)))
    let before = zoom
    zoom.followPointer(CGPoint(x: -0.2, y: 0.5), in: picture)
    check("an invalid trackpad position does not move the picture", zoom == before)
}

// MARK: - Fill and Fit (owner, 2026-12-05 and 2026-12-06), and the pan kept against the picture

/// The picture panes of the qualified screens, under the toolbar: the 13-inch iPad both ways, the Galaxy Fold's
/// cover and inner screens (pixels; only the shape matters), and the iPhone Duo closed, open and half folded.
let framingPanes: [(String, CGSize)] = [
    ("iPad 13-inch landscape", CGSize(width: 1376, height: 944)), ("iPad 13-inch portrait", CGSize(width: 1032, height: 1288)),
    ("Fold cover", CGSize(width: 1080, height: 2244)), ("Fold inner", CGSize(width: 1968, height: 1908)),
    ("Duo closed", CGSize(width: 382, height: 678)), ("Duo closed sideways", CGSize(width: 594, height: 466)),
    ("Duo open", CGSize(width: 951, height: 603)), ("Duo open upright", CGSize(width: 669, height: 885)),
    ("Duo half folded, upper page", CGSize(width: 669, height: 455.5)), ("Duo half folded, book page", CGSize(width: 455.5, height: 669)),
]
let macPictures = [CGSize(width: 3024, height: 1964), CGSize(width: 1920, height: 1080)]

/// The picture's corners on screen: at 1× it is fitted and centred in the pane.
func pictureCorners(_ z: Z, _ pane: CGSize) -> (CGPoint, CGPoint) {
    let c = z.content(in: pane)
    let origin = CGPoint(x: (pane.width - c.width) / 2, y: (pane.height - c.height) / 2)
    return (z.zoomedPoint(origin, in: pane), z.zoomedPoint(CGPoint(x: origin.x + c.width, y: origin.y + c.height), in: pane))
}
func pictureCovers(_ z: Z, _ pane: CGSize) -> Bool {
    let (tl, br) = pictureCorners(z, pane)
    return tl.x <= 0.01 && tl.y <= 0.01 && br.x >= pane.width - 0.01 && br.y >= pane.height - 0.01
}
func pictureInside(_ z: Z, _ pane: CGSize) -> Bool {
    let (tl, br) = pictureCorners(z, pane)
    return tl.x >= -0.01 && tl.y >= -0.01 && br.x <= pane.width + 0.01 && br.y <= pane.height + 0.01
}
func twoEdgesMet(_ z: Z, _ pane: CGSize) -> Bool {
    let (tl, br) = pictureCorners(z, pane)
    return (near(tl.x, 0, 0.01) && near(br.x, pane.width, 0.01)) || (near(tl.y, 0, 0.01) && near(br.y, pane.height, 0.01))
}
/// Never a bar: on each axis the picture either covers the pane or is centred in it.
func noBarFromPanning(_ z: Z, _ pane: CGSize) -> Bool {
    let (tl, br) = pictureCorners(z, pane)
    func axis(_ low: CGFloat, _ high: CGFloat, _ extent: CGFloat) -> Bool {
        high - low >= extent - 0.01 ? (low <= 0.01 && high >= extent - 0.01) : near(low, extent - high, 0.01)
    }
    return axis(tl.x, br.x, pane.width) && axis(tl.y, br.y, pane.height)
}
func framed(_ framing: Z.Framing, _ picture: CGSize, _ pane: CGSize) -> Z {
    var z = Z()
    z.resized(to: pane)
    z.setPicture(picture)
    z.setFraming(framing)
    return z
}

do {
    var fillCovers = true, fillCrops = true, fitWhole = true, fitIsOne = true, pans = true, reaches = true, floorPans = true
    for (name, pane) in framingPanes {
        for picture in macPictures {
            let fill = framed(.fill, picture, pane)
            if !pictureCovers(fill, pane) { fillCovers = false; print("  Fill does not cover \(name) \(picture): \(str(fill))") }
            if !twoEdgesMet(fill, pane) { fillCrops = false; print("  Fill crops more than two edges on \(name)") }
            if !near(fill.scale, Z.coverScale(picture: picture, pane: pane)) { fillCovers = false }
            let fit = framed(.fit, picture, pane)
            if !pictureInside(fit, pane) || !twoEdgesMet(fit, pane) { fitWhole = false; print("  Fit is not whole on \(name)") }
            if fit.scale != 1 || fit.offset != .zero || fit.isZoomed { fitIsOne = false }
            let middle = CGPoint(x: pane.width / 2, y: pane.height / 2)
            for push in [CGPoint(x: -1e5, y: 0), CGPoint(x: 1e5, y: 0), CGPoint(x: 0, y: -1e5), CGPoint(x: 0, y: 1e5),
                         CGPoint(x: 1e5, y: -1e5), CGPoint(x: 33, y: -12)] {
                var moved = fill
                moved.pinch(factor: 1, from: middle, to: CGPoint(x: middle.x + push.x, y: middle.y + push.y), in: pane)
                if !pictureCovers(moved, pane) { pans = false; print("  a pan shows a bar on \(name): \(str(moved))") }
                if push.x != 0 || push.y != 0, moved.scale != fill.scale { floorPans = false }
            }
            // All the way along the cropped axis, the picture's own edge meets the pane's.
            var far = fill
            far.pinch(factor: 1, from: .zero, to: CGPoint(x: 1e5, y: 1e5), in: pane)
            let (tl, _) = pictureCorners(far, pane)
            if !near(tl.x, 0, 0.01) || !near(tl.y, 0, 0.01) { reaches = false }
            if far.offset == .zero && Z.coverScale(picture: picture, pane: pane) > 1.001 { floorPans = false }
        }
    }
    check("Fill covers every qualified pane at the cover scale, both Mac shapes", fillCovers)
    check("Fill is cropped at two opposite edges only (the picture keeps its shape)", fillCrops)
    check("Fit shows the whole picture, meeting two opposite edges of every pane", fitWhole)
    check("Fit starts at 1×, centred, not zoomed", fitIsOne)
    check("panning a filled picture never brings a bar in, on every pane", pans)
    check("a pan all the way meets the picture's own edge", reaches)
    check("at Fill's floor two fingers pan the cropped picture and the scale stays", floorPans)
}

do {
    // The fix: a zoomed Fit picture moves inside the picture, not the pane (iPad upright, letterboxed top and bottom).
    let pane = CGSize(width: 1032, height: 1288), picture = CGSize(width: 3024, height: 1964)
    var ok = true
    for factor in [CGFloat(1.2), 1.5, 1.9, 2.0, 3.0, 5.0] {
        var z = framed(.fit, picture, pane)
        let middle = CGPoint(x: pane.width / 2, y: pane.height / 2)
        z.pinch(factor: factor, from: middle, to: middle, in: pane)
        for push in [CGPoint(x: 0, y: 1e5), CGPoint(x: 0, y: -1e5), CGPoint(x: 1e5, y: 1e5), CGPoint(x: -1e5, y: -1e5)] {
            var moved = z
            moved.pinch(factor: 1, from: middle, to: CGPoint(x: middle.x + push.x, y: middle.y + push.y), in: pane)
            if !noBarFromPanning(moved, pane) { ok = false; print("  \(factor)× pushed \(str(push)): \(str(moved))") }
        }
    }
    check("a zoomed Fit picture pans inside its own edges: covers the axes it outgrew, centred on the others", ok)
    var short = framed(.fit, picture, pane)
    short.pinch(factor: 1.5, from: CGPoint(x: 516, y: 644), to: CGPoint(x: 516, y: 644 + 400), in: pane)
    check("a picture still shorter than the pane stays centred top to bottom (no bar pulled in)", short.offset.height == 0)
    var unknown = Z()
    unknown.pinch(factor: 2, from: .zero, to: CGPoint(x: 1e5, y: 1e5), in: pane)
    check("with no picture known the pane stands for it, as before", near(unknown.offset.width, pane.width / 2) && near(unknown.offset.height, pane.height / 2))
}

do {
    let pane = CGSize(width: 951, height: 603), picture = CGSize(width: 3024, height: 1964)
    let floor = Z.coverScale(picture: picture, pane: pane)
    let middle = CGPoint(x: pane.width / 2, y: pane.height / 2)
    var z = framed(.fill, picture, pane)
    z.pinch(factor: 2, from: middle, to: middle, in: pane)
    check("a pinch zooms in from Fill (2× its floor)", near(z.scale, 2 * floor) && pictureCovers(z, pane))
    z.pinch(factor: 100, from: middle, to: middle, in: pane)
    check("Fill's ceiling is five times its floor", near(z.scale, 5 * floor) && near(z.ceiling(in: pane), 5 * floor))
    z.pinch(factor: 0.001, from: middle, to: middle, in: pane)
    check("pinching all the way out stops at Fill's floor, still covering", near(z.scale, floor) && pictureCovers(z, pane))

    var panned = framed(.fill, picture, pane)
    panned.pinch(factor: 1, from: middle, to: CGPoint(x: middle.x - 40, y: middle.y - 40), in: pane)
    let left = panned
    panned.settle()
    check("the lift after a pan at Fill's floor leaves the picture where the fingers left it", panned == left && panned.offset != .zero)
    var slight = framed(.fill, picture, pane)
    slight.pinch(factor: 1.01, from: middle, to: middle, in: pane)
    slight.settle()
    check("a lift within 2 % of Fill's floor is the floor", slight.scale == floor)

    // A turn or a fold: Fill stays Fill on the new pane, and a zoom over it keeps its ratio.
    var turned = framed(.fill, picture, CGSize(width: 1376, height: 944))
    turned.resized(to: CGSize(width: 1032, height: 1288))
    check("a turn keeps Fill on the new pane", near(turned.scale, Z.coverScale(picture: picture, pane: CGSize(width: 1032, height: 1288)))
          && pictureCovers(turned, CGSize(width: 1032, height: 1288)))
    var folded = framed(.fill, picture, CGSize(width: 669, height: 885))
    folded.pinch(factor: 2, from: CGPoint(x: 334, y: 442), to: CGPoint(x: 334, y: 442), in: CGSize(width: 669, height: 885))
    folded.resized(to: CGSize(width: 669, height: 455.5))
    check("a fold keeps the zoom over Fill's floor and the cover", near(folded.scale, 2 * Z.coverScale(picture: picture, pane: CGSize(width: 669, height: 455.5)))
          && pictureCovers(folded, CGSize(width: 669, height: 455.5)))

    // The toggle.
    var toggled = framed(.fill, picture, pane)
    toggled.pinch(factor: 3, from: middle, to: CGPoint(x: 10, y: 10), in: pane)
    toggled.setFraming(.fit)
    check("Fit is one tap from Fill: the whole picture, centred", toggled.scale == 1 && toggled.offset == .zero && pictureInside(toggled, pane))
    toggled.setFraming(.fill)
    check("and Fill again from Fit: the covering picture, centred", near(toggled.scale, floor) && toggled.offset == .zero)

    // Fill to Fit and back while two fingers pinch: the stroke carries on inside the new framing's range.
    var live = framed(.fill, picture, pane)
    var stroke = S()
    stroke.down(1, at: CGPoint(x: 400, y: 300), zoom: live)
    stroke.down(2, at: CGPoint(x: 500, y: 300), zoom: live)
    stroke.moved([1: CGPoint(x: 380, y: 300), 2: CGPoint(x: 540, y: 300)], zoom: &live, in: pane)
    live.setFraming(.fit)
    stroke.moved([1: CGPoint(x: 360, y: 300), 2: CGPoint(x: 560, y: 300)], zoom: &live, in: pane)
    live.setFraming(.fill)
    stroke.moved([1: CGPoint(x: 370, y: 300), 2: CGPoint(x: 550, y: 300)], zoom: &live, in: pane)
    stroke.up(1, zoom: &live)
    stroke.up(2, zoom: &live)
    check("switching framing during a pinch keeps the picture inside Fill's range and covering",
          live.scale >= floor - 0.001 && live.scale <= 5 * floor + 0.001 && pictureCovers(live, pane) && stroke.owner == .none)

    // A new picture shape (another display) keeps Fill.
    var reshaped = framed(.fill, picture, pane)
    reshaped.setPicture(CGSize(width: 1920, height: 1080))
    check("another display's shape keeps Fill at its new cover scale",
          near(reshaped.scale, Z.coverScale(picture: CGSize(width: 1920, height: 1080), pane: pane)) && pictureCovers(reshaped, pane))
    var first = Z()
    first.setFraming(.fill)
    first.setPicture(picture)
    first.resized(to: pane)
    check("Fill chosen before the first pane and frame arrive covers once they do", near(first.scale, floor) && pictureCovers(first, pane))
}

check("Full Screen Mirror starts in Fill and remembers a choice by its name",
      Z.Framing.saved(nil) == .fill && Z.Framing.saved("fit") == .fit && Z.Framing.saved("stretch") == .fill
          && Z.Framing.standard == .fill && Z.Framing.fill.toggled == .fit && Z.Framing.fit.toggled == .fill)

// MARK: - A shared window: its floor is its aspect fit, below the cover it starts at

/// A shared window is drawn at 1× to cover its pane (StreamFit.coverRect), and the zoom scales that about the
/// pane's middle. Computed here on its own, not with StreamFit, so the check stands apart from the code.
func coverOf(_ window: CGSize, in pane: CGSize) -> CGRect {
    let k = max(pane.width / window.width, pane.height / window.height)
    let w = window.width * k, h = window.height * k
    return CGRect(x: (pane.width - w) / 2, y: (pane.height - h) / 2, width: w, height: h)
}
func aspectFitOf(_ window: CGSize, in pane: CGSize) -> CGRect {
    let k = min(pane.width / window.width, pane.height / window.height)
    let w = window.width * k, h = window.height * k
    return CGRect(x: (pane.width - w) / 2, y: (pane.height - h) / 2, width: w, height: h)
}
func shown(_ z: Z, window: CGSize, in pane: CGSize) -> CGRect {
    let c = coverOf(window, in: pane)
    let tl = z.zoomedPoint(CGPoint(x: c.minX, y: c.minY), in: pane)
    let br = z.zoomedPoint(CGPoint(x: c.maxX, y: c.maxY), in: pane)
    return CGRect(x: tl.x, y: tl.y, width: br.x - tl.x, height: br.y - tl.y)
}
func near(_ a: CGRect, _ b: CGRect, _ tolerance: CGFloat = 0.01) -> Bool {
    near(a.minX, b.minX, tolerance) && near(a.minY, b.minY, tolerance) && near(a.width, b.width, tolerance) && near(a.height, b.height, tolerance)
}
func sharing(_ window: CGSize, in pane: CGSize) -> Z {
    var z = Z()
    z.resized(to: pane)
    z.setWindow(window)
    return z
}

do {
    // iPhone panes, upright and sideways, against windows whose shape is not the pane's: a fixed-size
    // portrait window, a 16:10 and a 16:9 one, and a square one.
    let panes = [CGSize(width: 393, height: 759), CGSize(width: 852, height: 361), CGSize(width: 1032, height: 1288)]
    let windows = [CGSize(width: 800, height: 1400), CGSize(width: 1440, height: 900), CGSize(width: 1920, height: 1080),
                   CGSize(width: 1000, height: 1000)]
    var startsCovering = true, pinchReachesFit = true, belowCover = true, fitButton = true, bars = true
    var cropsUntilFit = true, roundTrip = true, ceilingKept = true, settles = true
    for pane in panes {
        let middle = CGPoint(x: pane.width / 2, y: pane.height / 2)
        for window in windows {
            let fit = aspectFitOf(window, in: pane)
            let floor = Z.windowFitScale(window: window, pane: pane)
            let z = sharing(window, in: pane)
            if z.scale != 1 || !near(shown(z, window: window, in: pane), coverOf(window, in: pane)) { startsCovering = false }
            if !z.cropsWindow { cropsUntilFit = false; print("  not cropped at 1× \(window) in \(pane)") }

            // A pinch all the way out: the minimum is the aspect fit, not the cover.
            var pinched = z
            for _ in 0..<12 { pinched.pinch(factor: 0.8, from: middle, to: CGPoint(x: middle.x + 9, y: middle.y - 5), in: pane) }
            pinched.settle()
            if !near(pinched.scale, floor) || !near(shown(pinched, window: window, in: pane), fit) {
                pinchReachesFit = false
                print("  pinch out stops at \(str(pinched)), fit \(floor), \(window) in \(pane)")
            }
            if !(pinched.scale < 0.999) { belowCover = false }
            if pinched.cropsWindow { cropsUntilFit = false }
            // Bars only where the shapes differ: the fitted window meets two opposite edges of the pane.
            let r = shown(pinched, window: window, in: pane)
            let across = near(r.minX, 0, 0.01) && near(r.maxX, pane.width, 0.01)
            let down = near(r.minY, 0, 0.01) && near(r.maxY, pane.height, 0.01)
            if !(across || down) || r.minX < -0.01 || r.minY < -0.01 || r.maxX > pane.width + 0.01 || r.maxY > pane.height + 0.01 {
                bars = false
            }
            for q in [CGPoint(x: 3, y: 7), middle, CGPoint(x: pane.width - 2, y: pane.height - 9)] {
                if !near(pinched.unzoomedPoint(pinched.zoomedPoint(q, in: pane), in: pane), q, 0.01) { roundTrip = false }
            }

            // Fit from anywhere: zoomed in and panned off to a corner, one tap is the aspect fit, centred.
            var zoomed = z
            zoomed.pinch(factor: 3, from: middle, to: CGPoint(x: 20, y: 30), in: pane)
            zoomed.fitWindow()
            if !near(zoomed.scale, floor) || zoomed.offset != .zero || !near(shown(zoomed, window: window, in: pane), fit) {
                fitButton = false
            }

            var top = z
            top.pinch(factor: 100, from: middle, to: middle, in: pane)
            if !near(top.scale, Z.maxScale) || !near(top.ceiling(in: pane), Z.maxScale) { ceilingKept = false }

            var nearFloor = z
            nearFloor.fitWindow()
            nearFloor.pinch(factor: 1.01, from: middle, to: middle, in: pane)
            nearFloor.settle()
            var nearCover = z
            nearCover.pinch(factor: 1.015, from: middle, to: middle, in: pane)
            nearCover.settle()
            if !near(nearFloor.scale, floor) || nearCover.scale != 1 || nearCover.offset != .zero { settles = false }
        }
    }
    check("a shared window starts at 1×, its cover, as before", startsCovering)
    check("a pinch out on a shared window reaches its aspect fit, the minimum, not the cover crop", pinchReachesFit)
    check("that minimum is below 1× for every window whose shape is not the pane's", belowCover)
    check("at the minimum the whole window shows, bars only where the shapes differ", bars)
    check("Fit from a zoomed, panned window is the aspect fit, centred", fitButton)
    check("cropsWindow: true at the cover and zoomed, false once fitted", cropsUntilFit)
    check("below 1× a touch maps back and forth through the zoom", roundTrip)
    check("a shared window still zooms in to five times its cover", ceilingKept)
    check("a lift within 2 % of the fit is the fit, and within 2 % over the cover is the cover", settles)

    // The case on the installed build: a tall window on a phone pane, cropped top and bottom at 1×.
    let pane = CGSize(width: 393, height: 759), window = CGSize(width: 1440, height: 900)
    let expected = aspectFitOf(window, in: pane)
    var z = sharing(window, in: pane)
    z.pinch(factor: 0.01, from: CGPoint(x: 196, y: 380), to: CGPoint(x: 196, y: 380), in: pane)
    check("minimum zoom equals aspect fit for a 16:10 window on an upright iPhone",
          near(z.scale, z.floor(in: pane)) && near(z.floor(in: pane), expected.width / coverOf(window, in: pane).width)
          && near(shown(z, window: window, in: pane), expected))

    // An off-centre pinch keeps the window's pixel under the fingers while the window overflows the pane
    // (its cover is wider than the pane), and centres the axis it fits.
    do {
        var z = sharing(window, in: pane)
        let at = CGPoint(x: 80, y: 300)
        let under = z.unzoomedPoint(at, in: pane)
        z.pinch(factor: 0.8, from: at, to: at, in: pane)
        let shownWidth = coverOf(window, in: pane).width * z.scale
        check("a 1440×900 window pinched 1× to 0.8× about x = 80 keeps its pixel at x = 80 (971.5 wide, overflowing)",
              near(z.scale, 0.8) && near(shownWidth, 971.5, 0.1) && near(z.zoomedPoint(under, in: pane).x, 80, 0.01))
        check("…and centres it top to bottom, where it now fits", z.offset.height == 0
              && near(shown(z, window: window, in: pane).midY, pane.height / 2, 0.01))
        var anchored = true, inside = true
        var w = sharing(window, in: pane)
        for (i, factor) in [CGFloat(0.95), 0.9, 1.3, 1.6, 0.85, 0.7, 0.9].enumerated() {
            let from = CGPoint(x: 40 + CGFloat(i) * 47, y: 120 + CGFloat(i) * 61)
            let to = CGPoint(x: from.x + 6, y: from.y - 4)
            let was = w.unzoomedPoint(from, in: pane)
            w.pinch(factor: factor, from: from, to: to, in: pane)
            let r = shown(w, window: window, in: pane)
            // The anchor holds on each axis the window overflows, unless that axis's edge stopped it.
            let edgeX = near(r.minX, 0, 0.01) || near(r.maxX, pane.width, 0.01)
            if r.width > pane.width + 0.01, !edgeX, !near(w.zoomedPoint(was, in: pane).x, to.x, 0.01) { anchored = false }
            func axis(_ low: CGFloat, _ high: CGFloat, _ extent: CGFloat) -> Bool {
                high - low >= extent - 0.01 ? (low <= 0.01 && high >= extent - 0.01) : near(low, extent - high, 0.01)
            }
            if !axis(r.minX, r.maxX, pane.width) || !axis(r.minY, r.maxY, pane.height) { inside = false }
        }
        check("a shared window's pinches keep the pixel under the fingers across its overflow", anchored)
        check("…never pull a bar in on an overflowing axis, and centre the axis it fits", inside)
    }

    // A fitted window stays fitted as the pane or the window's shape changes; another zoom keeps its scale.
    var fitted = sharing(window, in: pane)
    fitted.fitWindow()
    fitted.resized(to: CGSize(width: 852, height: 361))
    let turnedFit = near(shown(fitted, window: window, in: CGSize(width: 852, height: 361)), aspectFitOf(window, in: CGSize(width: 852, height: 361)))
    fitted.setWindow(CGSize(width: 800, height: 1400))
    var wide = sharing(window, in: CGSize(width: 852, height: 361))
    wide.fitWindow()
    wide.resized(to: pane)
    let backFit = near(shown(wide, window: window, in: pane), aspectFitOf(window, in: pane))
    check("a fitted window stays fitted turned back upright, where its fit is smaller", backFit)
    check("a fitted window stays fitted through a turn and a new window shape",
          turnedFit && near(shown(fitted, window: CGSize(width: 800, height: 1400), in: CGSize(width: 852, height: 361)),
                            aspectFitOf(CGSize(width: 800, height: 1400), in: CGSize(width: 852, height: 361))))
    let matched = sharing(CGSize(width: 786, height: 1518), in: pane)
    check("a window of the pane's own shape: its floor is 1× and nothing is cropped",
          near(matched.floor(in: pane), 1) && !matched.cropsWindow)
    // The Mac changing its frame from 786×1518 to 1440×900: an untouched window stays at its cover,
    // while an explicit Fit follows the new aspect fit.
    let nextShape = CGSize(width: 1440, height: 900)
    var changed = sharing(CGSize(width: 786, height: 1518), in: pane)
    changed.setWindow(nextShape)
    check("a frame change from the pane's shape to 1440×900 leaves an untouched window at its cover",
          changed.scale == 1 && !changed.fitChosen && changed.cropsWindow
          && near(shown(changed, window: nextShape, in: pane), coverOf(nextShape, in: pane)))
    var changedFit = sharing(CGSize(width: 786, height: 1518), in: pane)
    changedFit.fitWindow()
    changedFit.setWindow(nextShape)
    check("…while an explicit Fit follows the new aspect fit",
          near(changedFit.scale, changedFit.floor(in: pane)) && changedFit.fitChosen && !changedFit.cropsWindow
          && near(shown(changedFit, window: nextShape, in: pane), aspectFitOf(nextShape, in: pane)))
    // A window 13 points taller than its cover's pane at 1× (6.5 at each edge): cropped, so Fit shows.
    let taller = sharing(CGSize(width: 786, height: 1544), in: pane)
    check("a window cropped 6.5 points at each edge offers Fit, though within the stroke's 2 % of its fit",
          taller.cropsWindow && taller.scale < taller.floor(in: pane) * Z.wholeBelow)
    var fittedTaller = taller
    fittedTaller.fitWindow()
    check("…and not once fitted", !fittedTaller.cropsWindow)
    // The Mac fits a resizable window to the pane in even pixels: a hair off its shape is not a crop.
    let rounded = sharing(CGSize(width: 786, height: 1512), in: pane)
    check("a window a rounding off the pane's shape at 1× shows no Fit", rounded.floor(in: pane) < 1 && !rounded.cropsWindow)
    var unshared = sharing(window, in: pane)
    unshared.fitWindow()
    unshared.setWindow(.zero)
    check("no shared window: the floor is the framing's again (1× in Fit)", unshared.scale == 1 && Z().floor(in: pane) == 1 && !unshared.cropsWindow)
    var reset = sharing(window, in: pane)
    reset.fitWindow()
    reset.reset()
    check("reset (another source) is the cover at 1×, as before", reset.scale == 1 && reset.offset == .zero)
}

// MARK: - A shared window over a docked keyboard: the renderer's own rect (StreamFit.Transition)

/// What HEVCDisplayView draws: Transition.rect (the cover, shifted at rest by the focused field, unshifted
/// once zoomed) through the zoom's transform in the visible pane.
func drawnScoped(_ z: Z, window: CGSize, pane: StreamFit.Pane, focus: CGRect?) -> CGRect {
    var t = StreamFit.Transition()
    t.update(pane: pane, frame: window, now: 0)
    var current = z
    current.resized(to: pane.zoomSize)
    return t.rect(frame: window, zoom: current, focus: focus).applying(current.drawTransform(in: pane.zoomSize))
}
func keyboardWindow(_ window: CGSize, pane: StreamFit.Pane, focus: CGRect?) -> Z {
    var z = Z()
    z.resized(to: pane.zoomSize)
    z.setWindow(window)
    z.setRest(StreamFit.focusRest(pane: pane, frame: window, focus: focus))
    return z
}

do {
    // A 393×759 pane, a 300-point docked keyboard, a 1440×900 window, a field centred at 40 % of its width.
    let pane = StreamFit.Pane(size: CGSize(width: 393, height: 759), inset: 300)
    let window = CGSize(width: 1440, height: 900)
    let field = CGRect(x: 0.35, y: 0.45, width: 0.1, height: 0.04)
    var z = keyboardWindow(window, pane: pane, focus: field)
    let before = drawnScoped(z, window: window, pane: pane, focus: field)
    check("at rest the field moves the window off centre (the renderer's shift is the zoom's rest)",
          near(z.rest.width, before.minX - (pane.zoomSize.width - before.width) / 2, 0.01) && abs(z.rest.width) > 10
          && z.windowRect(in: pane.zoomSize).map { near($0, before) } == true)
    let at = CGPoint(x: 80, y: 200)
    let fraction = (at.x - before.minX) / before.width
    z.pinch(factor: 0.8, from: at, to: at, in: pane.zoomSize)
    let after = drawnScoped(z, window: window, pane: pane, focus: field)
    check("a pinch 1× to 0.8× about x = 80 over the keyboard keeps that pixel at x = 80",
          near(after.minX + fraction * after.width, 80, 0.01))
    check("…drawn 587.52 wide from x = -61.81, no edge exposed",
          near(after.width, 587.52, 0.01) && near(after.minX, -61.81, 0.01) && after.minX <= 0 && after.maxX >= 393
          && z.windowRect(in: pane.zoomSize).map { near($0, after) } == true)
    var stroke = S()
    var live = keyboardWindow(window, pane: pane, focus: field)
    let start = drawnScoped(live, window: window, pane: pane, focus: field)
    let a = CGPoint(x: 40, y: 200), b = CGPoint(x: 160, y: 200)
    let anchor = (CGFloat(100) - start.minX) / start.width
    stroke.down(1, at: a, zoom: live, panZoomedPicture: false)
    stroke.down(2, at: b, zoom: live, panZoomedPicture: false)
    stroke.moved([1: CGPoint(x: 52, y: 200), 2: CGPoint(x: 148, y: 200)], zoom: &live, in: pane.zoomSize)
    let pinched = drawnScoped(live, window: window, pane: pane, focus: field)
    check("a two-finger pinch over the keyboard keeps the pixel under its midpoint where it showed",
          stroke.owner == .picture && near(pinched.minX + anchor * pinched.width, 100, 0.01))
    stroke.moved([1: CGPoint(x: 40, y: 200), 2: CGPoint(x: 160, y: 200)], zoom: &live, in: pane.zoomSize)
    stroke.up(1, zoom: &live)
    stroke.up(2, zoom: &live)
    let back = drawnScoped(live, window: window, pane: pane, focus: field)
    check("pinched back to 1× and lifted: at rest again where it started, the shift the field's",
          live.scale == 1 && live.offset == .zero && near(back, start))
}

do {
    // Fit from the positioned drawing, all four edges, apart from the stroke's 2 % band.
    let pane = CGSize(width: 393, height: 759), window = CGSize(width: 786, height: 1512)
    var z = sharing(window, in: pane)
    let middle = CGPoint(x: 196.5, y: 379.5)
    z.pinch(factor: 1.5, from: middle, to: middle, in: pane)
    z.pinch(factor: 1 / 1.5, from: middle, to: CGPoint(x: middle.x + 4, y: middle.y), in: pane)
    let r = z.windowRect(in: pane)!
    check("a rounding-off window panned 4 points at 1×: drawn 0 to 394.56, 1.56 past the right edge, so Fit shows",
          z.scale == 1 && near(r.minX, 0, 0.01) && near(r.maxX, 394.56, 0.01) && z.cropsWindow)
    z.settle()
    let lifted = z.windowRect(in: pane)!
    check("…and the lift, within the stroke's 2 % of its fit, settles it whole: no Fit then",
          near(z.scale, z.floor(in: pane)) && lifted.minX >= -0.01 && lifted.maxX <= 393.01 && !z.cropsWindow)
    let centred = sharing(window, in: pane)
    check("…and centred it is under a point past each edge: no Fit", !centred.cropsWindow)

    // At rest, a field shifting a window 2 points past the top of a 393×459 visible pane.
    let kb = StreamFit.Pane(size: CGSize(width: 393, height: 759), inset: 300)
    let tall = CGSize(width: 786, height: 922)
    let low = CGRect(x: 0.4, y: 0.9, width: 0.1, height: 0.04)
    let shifted = keyboardWindow(tall, pane: kb, focus: low)
    let drawn = drawnScoped(shifted, window: tall, pane: kb, focus: low)
    check("a field shifts a 786×922 window to y = -2…459 at rest, and Fit shows",
          near(drawn.minY, -2, 0.01) && near(drawn.maxY, 459, 0.01) && shifted.windowRect(in: kb.zoomSize).map { near($0, drawn) } == true
          && shifted.cropsWindow)
    let unshifted = keyboardWindow(tall, pane: kb, focus: nil)
    check("…centred with no field (a point past each edge): no Fit", !unshifted.cropsWindow)
    var fitted = shifted
    fitted.fitWindow()
    let fit = drawnScoped(fitted, window: tall, pane: kb, focus: low)
    check("Fit over the keyboard: the whole window inside the visible pane, no Fit after",
          fit.minY >= -0.01 && fit.maxY <= kb.zoomSize.height + 0.01 && fit.minX >= -0.01 && fit.maxX <= 393.01 && !fitted.cropsWindow)

    // windowRect is the renderer's rect at every zoom, at rest or not, keyboard or not.
    var same = true
    for (pane, focus) in [(kb, Optional(low)), (kb, nil), (StreamFit.Pane(size: CGSize(width: 393, height: 759), inset: 0), Optional(low))] {
        for w in [CGSize(width: 1440, height: 900), tall, CGSize(width: 800, height: 1400)] {
            var z = keyboardWindow(w, pane: pane, focus: focus)
            for (factor, dx) in [(CGFloat(1), CGFloat(0)), (0.9, 7), (1.7, -30), (0.5, 3), (3, 40)] {
                z.pinch(factor: factor, from: CGPoint(x: 120, y: 150), to: CGPoint(x: 120 + dx, y: 150), in: pane.zoomSize)
                if let r = z.windowRect(in: pane.zoomSize), !near(r, drawnScoped(z, window: w, pane: pane, focus: focus)) { same = false }
            }
        }
    }
    check("windowRect is where the renderer draws the window, every zoom, keyboard and field", same)
}

// MARK: - Review of 8d467d2f: a roundoff under 1× at the lift, and the centred cover under the fingers

do {
    // Medium 1. A 393×759 pane, a 300-point docked keyboard, a 1440×900 window, the field at 40 %, then 60 %.
    let pane = StreamFit.Pane(size: CGSize(width: 393, height: 759), inset: 300)
    let window = CGSize(width: 1440, height: 900)
    let at40 = CGRect(x: 0.35, y: 0.45, width: 0.1, height: 0.04), at60 = CGRect(x: 0.55, y: 0.45, width: 0.1, height: 0.04)
    func fingers(_ spacing: CGFloat) -> [Int: CGPoint] { [1: CGPoint(x: 80 - spacing / 2, y: 200), 2: CGPoint(x: 80 + spacing / 2, y: 200)] }
    var live = keyboardWindow(window, pane: pane, focus: at40)
    let start = drawnScoped(live, window: window, pane: pane, focus: at40)
    let anchor = (80 - start.minX) / start.width
    var stroke = S()
    stroke.down(1, at: fingers(100)[1]!, zoom: live, panZoomedPicture: false)
    stroke.down(2, at: fingers(100)[2]!, zoom: live, panZoomedPicture: false)
    stroke.moved(fingers(80), zoom: &live, in: pane.zoomSize)
    let out = drawnScoped(live, window: window, pane: pane, focus: at40)
    check("spacing 100 to 80 about x = 80: 0.8×, 587.52 wide from x = -61.808, the pixel still at 80",
          stroke.owner == .picture && near(live.scale, 0.8) && near(out.width, 587.52) && near(out.minX, -61.808) && near(out.minX + anchor * out.width, 80))
    stroke.moved(fingers(82), zoom: &live, in: pane.zoomSize)
    let between = drawnScoped(live, window: window, pane: pane, focus: at40)
    check("…to 82: 0.82×, the pixel still at 80", near(live.scale, 0.82) && near(between.minX + anchor * between.width, 80))
    stroke.moved(fingers(100), zoom: &live, in: pane.zoomSize)
    check("…back to 100, the fingers down: drawn where it started", near(drawnScoped(live, window: window, pane: pane, focus: at40), start, 0.001))
    stroke.up(1, zoom: &live)
    stroke.up(2, zoom: &live)
    check("lifted: exactly 1×, at rest, drawn where it started (x = -97.26)",
          live.scale == 1 && live.offset == .zero && near(drawnScoped(live, window: window, pane: pane, focus: at40), start, 0.001) && near(start.minX, -97.26))
    live.setRest(StreamFit.focusRest(pane: pane, frame: window, focus: at60))
    let moved = drawnScoped(live, window: window, pane: pane, focus: at60)
    check("…and the focus moving from 40 % to 60 % moves it to x = -244.14, not the stuck -97.26",
          near(moved.minX, -244.14) && live.windowRect(in: pane.zoomSize).map { near($0, moved, 0.001) } == true)

    // Roundoff either side of 1× is 1× at the lift; a zoom someone made just under it is not.
    let at = CGPoint(x: 80, y: 200)
    for (name, factor) in [("under", CGFloat(0.9999999999999999)), ("over", CGFloat(1.0000000000000002))] {
        var z = keyboardWindow(window, pane: pane, focus: at40)
        z.pinch(factor: factor, from: at, to: at, in: pane.zoomSize)
        let off = z.scale != 1
        z.settle()
        check("a lift one roundoff \(name) 1× is 1×, at rest", off && z.scale == 1 && z.offset == .zero
              && near(drawnScoped(z, window: window, pane: pane, focus: at40), start, 0.001))
    }
    var slight = keyboardWindow(window, pane: pane, focus: at40)
    slight.pinch(factor: 0.999, from: at, to: at, in: pane.zoomSize)
    slight.settle()
    check("a lift at 0.999× stays 0.999×: roundoff only, not a band under 1×", near(slight.scale, 0.999, 1e-12))
}

do {
    // Medium 2. The same pane, a 1536×918 window, the field's middle at 37.5 % (a shift of exactly 96).
    let pane = StreamFit.Pane(size: CGSize(width: 393, height: 759), inset: 300)
    let window = CGSize(width: 1536, height: 918)
    let field = CGRect(x: 0.25, y: 0.45, width: 0.25, height: 0.04), other = CGRect(x: 0.55, y: 0.45, width: 0.1, height: 0.04)
    func fingers(_ spacing: CGFloat, _ middle: CGFloat) -> [Int: CGPoint] {
        [1: CGPoint(x: middle - spacing / 2, y: 200), 2: CGPoint(x: middle + spacing / 2, y: 200)]
    }
    var live = keyboardWindow(window, pane: pane, focus: field)
    let start = drawnScoped(live, window: window, pane: pane, focus: field)
    check("a 1536×918 window, the field at 37.5 %: at rest 96 points right of centre (768 wide from x = -91.5)",
          live.rest == CGSize(width: 96, height: 0) && near(start.minX, -91.5) && near(start.width, 768))
    let anchor = (196.5 - start.minX) / start.width
    var stroke = S()
    stroke.down(1, at: fingers(100, 196.5)[1]!, zoom: live, panZoomedPicture: false)
    stroke.down(2, at: fingers(100, 196.5)[2]!, zoom: live, panZoomedPicture: false)
    stroke.moved(fingers(150, 196.5), zoom: &live, in: pane.zoomSize)
    let spread = drawnScoped(live, window: window, pane: pane, focus: field)
    check("spread 100 to 150 about x = 196.5: 1.5×, the pixel still at 196.5",
          stroke.owner == .picture && near(live.scale, 1.5) && near(spread.minX + anchor * spread.width, 196.5))
    stroke.moved(fingers(100, 100.5), zoom: &live, in: pane.zoomSize)
    let centred = drawnScoped(live, window: window, pane: pane, focus: field)
    check("back to 100 centred at x = 100.5, the fingers down: the centred cover (x = -187.5), the pixel at 100.5, not 196.5",
          stroke.owner == .picture && live.scale == 1 && live.offset == .zero
          && near(centred.minX, -187.5) && near(centred.width, 768) && near(centred.minX + anchor * centred.width, 100.5))
    check("…and Fit's geometry is that drawing", live.windowRect(in: pane.zoomSize).map { near($0, centred, 0.001) } == true && live.cropsWindow)
    stroke.up(1, zoom: &live)
    stroke.up(2, zoom: &live)
    check("lifted there: it stays the centred cover", live.scale == 1 && near(drawnScoped(live, window: window, pane: pane, focus: field), centred, 0.001))
    live.setRest(StreamFit.focusRest(pane: pane, frame: window, focus: other))
    let kept = drawnScoped(live, window: window, pane: pane, focus: other)
    check("…and a focus move to 60 % leaves it there, for the drawing and for Fit",
          near(kept, centred, 0.001) && live.windowRect(in: pane.zoomSize).map { near($0, centred, 0.001) } == true)

    // A stroke that settles where the field would put the window: the shift follows the field again.
    let shift = live.rest.width
    stroke.down(1, at: fingers(100, 196.5)[1]!, zoom: live, panZoomedPicture: false)
    stroke.down(2, at: fingers(100, 196.5)[2]!, zoom: live, panZoomedPicture: false)
    stroke.moved(fingers(150, 196.5), zoom: &live, in: pane.zoomSize)
    let again = drawnScoped(live, window: window, pane: pane, focus: other)
    check("a pinch from the centred cover starts from it: the pixel under x = 196.5 stays there",
          near(again.minX + (196.5 - centred.minX) / centred.width * again.width, 196.5))
    stroke.moved(fingers(100, 196.5 + shift), zoom: &live, in: pane.zoomSize)
    let there = drawnScoped(live, window: window, pane: pane, focus: other)
    check("…panned to where the 60 % field puts it (x = -264.3), the fingers down", near(shift, -76.8) && near(there.minX, -264.3))
    stroke.up(1, zoom: &live)
    stroke.up(2, zoom: &live)
    check("lifted there: at rest again, drawn where it was", live.scale == 1 && live.offset == .zero
          && near(drawnScoped(live, window: window, pane: pane, focus: other), there, 0.001))
    live.setRest(StreamFit.focusRest(pane: pane, frame: window, focus: field))
    check("…and the shift follows the field again (back to x = -91.5)",
          near(drawnScoped(live, window: window, pane: pane, focus: field), start, 0.001))
}

do {
    // What ends a hold, and what does not.
    let pane = StreamFit.Pane(size: CGSize(width: 393, height: 759), inset: 300)
    let window = CGSize(width: 1536, height: 918)
    let field = CGRect(x: 0.25, y: 0.45, width: 0.25, height: 0.04)
    let rest = drawnScoped(keyboardWindow(window, pane: pane, focus: field), window: window, pane: pane, focus: field)
    let middle = CGPoint(x: 196.5, y: 200)
    // The centred cover, as the stroke above left it.
    var centred = keyboardWindow(window, pane: pane, focus: field)
    centred.pinch(factor: 1.5, from: middle, to: middle, in: pane.zoomSize)
    centred.pinch(factor: 1 / 1.5, from: middle, to: CGPoint(x: 100.5, y: 200), in: pane.zoomSize)
    centred.settle()
    let cover = drawnScoped(centred, window: window, pane: pane, focus: field)
    check("the centred cover again, by steps: 768 wide from x = -187.5 after the lift", centred.scale == 1 && near(cover.minX, -187.5) && near(cover.width, 768))
    var other = centred
    other.reset()
    check("another source (reset) from the centred cover: at rest, the field's shift back (x = -91.5)",
          near(drawnScoped(other, window: window, pane: pane, focus: field), rest, 0.001))
    // A lift 1 % over the cover at the centred position is the centred cover, not the field's.
    var over = keyboardWindow(window, pane: pane, focus: field)
    over.pinch(factor: 1.5, from: middle, to: middle, in: pane.zoomSize)
    over.pinch(factor: 1.01 / 1.5, from: middle, to: CGPoint(x: 99.54, y: 200), in: pane.zoomSize)
    let before = drawnScoped(over, window: window, pane: pane, focus: field)
    over.settle()
    let after = drawnScoped(over, window: window, pane: pane, focus: field)
    check("a lift at 1.01× over the centre settles on the centred cover, a hair from where it was, not the field's",
          over.scale == 1 && near(after.minX, -187.5, 0.01) && abs(after.minX - before.minX) < 4)

    // Something other than a pinch moving the picture back to 1× with no offset ends the hold: the field's again.
    let wide = CGSize(width: 1440, height: 900), tall = CGSize(width: 786, height: 1518)
    let at40 = CGRect(x: 0.35, y: 0.45, width: 0.1, height: 0.04)
    var panned = keyboardWindow(wide, pane: pane, focus: at40)
    panned.pinch(factor: 1.5, from: middle, to: middle, in: pane.zoomSize)
    panned.pinch(factor: 1 / 1.5, from: middle, to: CGPoint(x: 246.5, y: 200), in: pane.zoomSize)
    panned.settle()
    check("a 1440×900 window panned 50 points at 1×: 123.44 right of centre, kept at the lift", panned.scale == 1 && near(panned.offset.width, 123.44))
    var reshaped = panned
    reshaped.setWindow(tall)
    reshaped.setRest(StreamFit.focusRest(pane: pane, frame: tall, focus: at40))
    let followed = drawnScoped(reshaped, window: tall, pane: pane, focus: at40)
    check("the window then 786×1518 (no room across): centred across by its shape, so the field's shift again (y = -127.23)",
          reshaped.scale == 1 && reshaped.offset == .zero && near(followed.minY, -127.23, 0.01) && near(followed.minX, 0, 0.01))
    let sideways = StreamFit.Pane(size: CGSize(width: 852, height: 561), inset: 200)
    var turned = panned
    turned.resized(to: sideways.zoomSize)
    turned.setRest(StreamFit.focusRest(pane: sideways, frame: wide, focus: at40))
    let turnedDrawn = drawnScoped(turned, window: wide, pane: sideways, focus: at40)
    var fresh = keyboardWindow(wide, pane: sideways, focus: at40)
    fresh.setRest(StreamFit.focusRest(pane: sideways, frame: wide, focus: at40))
    check("…or the pane then 852×361 (no room across): the field's shift again, as a window never panned",
          turned.scale == 1 && turned.offset == .zero && abs(turned.rest.height) > 1
          && near(turnedDrawn, drawnScoped(fresh, window: wide, pane: sideways, focus: at40), 0.001))
    // The centred cover is not moved by another pane: it stays the stroke's.
    var kept = centred
    kept.resized(to: CGSize(width: 393, height: 409))
    let shorter = StreamFit.Pane(size: CGSize(width: 393, height: 759), inset: 350)
    kept.setRest(StreamFit.focusRest(pane: shorter, frame: window, focus: field))
    let keptDrawn = drawnScoped(kept, window: window, pane: shorter, focus: field)
    check("a taller keyboard under the centred cover: still centred (the pane moved nothing)",
          kept.scale == 1 && kept.offset == .zero && abs(kept.rest.width) > 1 && near(keptDrawn.midX, 196.5, 0.001))
}

do {
    // Section 7 of design-r4: a window of exactly the pane's shape covers it, and the keyboard's shrink
    // keeps that cover and the field's shift, as a window a rounding off the shape already does.
    let full = CGSize(width: 393, height: 759)
    let kb = StreamFit.Pane(size: full, inset: 300)
    let field = CGRect(x: 0.35, y: 0.45, width: 0.1, height: 0.04)
    let exact = CGSize(width: 786, height: 1518), roundoff = CGSize(width: 786, height: 1512)
    var z = Z()
    z.resized(to: full)
    z.setWindow(exact)
    check("a 786×1518 window at rest in its own-shaped 393×759 pane is the pane, at 1×",
          z.scale == 1 && z.windowRect(in: full).map { near($0, CGRect(origin: .zero, size: full)) } == true && !z.cropsWindow)
    z.resized(to: kb.zoomSize)
    z.setRest(StreamFit.focusRest(pane: kb, frame: exact, focus: field))
    let drawn = drawnScoped(z, window: exact, pane: kb, focus: field)
    check("…and the keyboard taking 300 points keeps it covering the visible pane, following the field (y = -127.23, not 0.605× letterboxed)",
          z.scale == 1 && drawn.minX <= 0.01 && drawn.maxX >= 392.99 && drawn.minY <= 0.01 && drawn.maxY >= kb.zoomSize.height - 0.01
          && near(drawn.minX, 0) && near(drawn.minY, -127.23, 0.01) && z.windowRect(in: kb.zoomSize).map { near($0, drawn) } == true)
    var r = Z()
    r.resized(to: full)
    r.setWindow(roundoff)
    r.resized(to: kb.zoomSize)
    r.setRest(StreamFit.focusRest(pane: kb, frame: roundoff, focus: field))
    let drawnRoundoff = drawnScoped(r, window: roundoff, pane: kb, focus: field)
    check("a 786×1512 window a rounding off the shape does the same, unchanged (y = -125.82)",
          r.scale == 1 && drawnRoundoff.minX <= 0.01 && drawnRoundoff.maxX >= 392.99
          && near(drawnRoundoff.minY, -125.82, 0.01))

    // An explicit Fit is the user's choice, not the floor: it survives the keyboard's shrink even when
    // the old floor is 1× (the window's shape is the pane's), where the ordinary cover sits too.
    var fit = Z()
    fit.resized(to: full)
    fit.setWindow(exact)
    let middle = CGPoint(x: full.width / 2, y: full.height / 2)
    fit.pinch(factor: 2, from: middle, to: middle, in: full)
    fit.settle()
    fit.fitWindow()
    fit.resized(to: kb.zoomSize)
    let fittedDrawn = drawnScoped(fit, window: exact, pane: kb, focus: field)
    check("an explicit Fit, then the keyboard: the whole window in the visible pane (459/759×), not a 393×759 crop",
          near(fit.scale, fit.floor(in: kb.zoomSize)) && fit.scale < 0.999
          && near(fittedDrawn, aspectFitOf(exact, in: kb.zoomSize)) && !fit.cropsWindow)
    // A fresh window, the keyboard open first, Fit chosen there, then the keyboard closed and reopened.
    fit = Z()
    fit.resized(to: full)
    fit.setWindow(exact)
    fit.resized(to: kb.zoomSize)
    fit.fitWindow()
    fit.resized(to: full)
    fit.resized(to: kb.zoomSize)
    let reopened = drawnScoped(fit, window: exact, pane: kb, focus: field)
    check("…and Fit chosen with the keyboard open survives closing and reopening it",
          near(fit.scale, fit.floor(in: kb.zoomSize)) && near(reopened, aspectFitOf(exact, in: kb.zoomSize)) && !fit.cropsWindow)
    fit.reset()
    fit.resized(to: kb.zoomSize)
    let afterReset = drawnScoped(fit, window: exact, pane: kb, focus: field)
    check("…while a reset window covers the visible pane again and follows the field",
          fit.scale == 1 && near(afterReset.minY, -127.23, 0.01) && afterReset.maxY >= kb.zoomSize.height - 0.01)
}

print("\(passes) passed, \(fails) failed")
exit(fails == 0 ? 0 : 1)
