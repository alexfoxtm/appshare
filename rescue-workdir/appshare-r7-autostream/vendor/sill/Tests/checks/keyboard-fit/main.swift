// StreamFit (iOSClient/StreamFit.swift) with StreamZoom: the scoped viewer's fit above the iPad's software
// keyboard (TB-21, docs/steps/2026-11-26-t3-ipad-keyboard-fit.md). For each screen (iPad 13" and 11"
// sideways and upright), each keyboard (none, a docked full-height one, a hardware keyboard's shortcut bar,
// a mid-height one, a floating one, a split or undocked one) and each Mac window (one that takes the size
// asked, a wide, a tall and a square one): what the keyboard takes from the pane, the area the Mac window is
// fitted to, the rect the picture is drawn in (whole, as large as fits, centred, filling the pane above a
// docked keyboard), and a touch's way back to the Mac window (centre, corners, edges, the black bars, the
// zoom); hiding the keyboard returns the whole pane, and a turn with the keyboard up re-fits.
//   python3 Tests/checks/module.py keyboard-fit . .build/checks/keyboard-fit/check
import CoreGraphics
import Foundation

var fails = 0, passes = 0
func check(_ name: String, _ ok: Bool) { if ok { passes += 1; print("ok   \(name)") } else { fails += 1; print("FAIL \(name)") } }
func near(_ a: CGFloat, _ b: CGFloat, _ tolerance: CGFloat = 0.001) -> Bool { abs(a - b) <= tolerance }
func near(_ a: CGPoint, _ b: CGPoint, _ tolerance: CGFloat = 0.001) -> Bool { near(a.x, b.x, tolerance) && near(a.y, b.y, tolerance) }
func str(_ r: CGRect) -> String { String(format: "(%.1f, %.1f, %.1f×%.1f)", r.minX, r.minY, r.width, r.height) }
func str(_ s: CGSize) -> String { String(format: "%.1f×%.1f", s.width, s.height) }

/// The scoped header (ScopedWindowHeader) above the pane, as on the iPad.
let toolbar: CGFloat = 52

struct Screen { let name: String; let size: CGSize }
let screens = [
    Screen(name: "13-inch sideways 1366×1024", size: CGSize(width: 1366, height: 1024)),
    Screen(name: "11-inch sideways 1024×768", size: CGSize(width: 1024, height: 768)),
    Screen(name: "13-inch upright 1024×1366", size: CGSize(width: 1024, height: 1366)),
    Screen(name: "11-inch upright 768×1024", size: CGSize(width: 768, height: 1024)),
]

enum Docked { case docked, notDocked }
struct Keyboard { let name: String; let frame: (CGSize) -> CGRect?; let docked: Docked }
let keyboards = [
    Keyboard(name: "no keyboard", frame: { _ in nil }, docked: .notDocked),
    Keyboard(name: "docked full-height (45 %)", frame: { s in CGRect(x: 0, y: s.height * 0.55, width: s.width, height: s.height * 0.45) }, docked: .docked),
    Keyboard(name: "hardware shortcut bar 55 pt", frame: { s in CGRect(x: 0, y: s.height - 55, width: s.width, height: 55) }, docked: .docked),
    Keyboard(name: "hardware shortcut bar 70 pt", frame: { s in CGRect(x: 0, y: s.height - 70, width: s.width, height: 70) }, docked: .docked),
    Keyboard(name: "docked mid-height (30 %)", frame: { s in CGRect(x: 0, y: s.height * 0.7, width: s.width, height: s.height * 0.3) }, docked: .docked),
    Keyboard(name: "floating 320×260", frame: { s in CGRect(x: s.width - 340, y: s.height - 300, width: 320, height: 260) }, docked: .notDocked),
    Keyboard(name: "floating at the bottom edge", frame: { s in CGRect(x: s.width / 2 - 160, y: s.height - 260, width: 320, height: 260) }, docked: .notDocked),
    Keyboard(name: "split, raised", frame: { s in CGRect(x: 0, y: s.height * 0.35, width: s.width, height: s.height * 0.3) }, docked: .notDocked),
    Keyboard(name: "undocked full width, 20 pt above the bottom", frame: { s in CGRect(x: 0, y: s.height * 0.55 - 20, width: s.width, height: s.height * 0.45) }, docked: .notDocked),
    Keyboard(name: "zero height (hidden report)", frame: { s in CGRect(x: 0, y: s.height, width: s.width, height: 0) }, docked: .notDocked),
]

/// A Mac window: nil takes the size asked (the host fits it 1:1, the usual case), else its own size in
/// points (it cannot take the shape: a minimum size, a fixed aspect).
struct MacWindow { let name: String; let own: CGSize? }
let windows = [
    MacWindow(name: "takes the size asked", own: nil),
    MacWindow(name: "wide 1600×900", own: CGSize(width: 1600, height: 900)),
    MacWindow(name: "tall 700×1200", own: CGSize(width: 700, height: 1200)),
    MacWindow(name: "square 900×900", own: CGSize(width: 900, height: 900)),
]
let backing: CGFloat = 2   // the frame in pixels, the window in points

/// Everything one layout gives: the pane, the inset, the visible pane (in the pane's own space), the fit
/// asked of the Mac, the Mac window that came, the frame, the drawn rect.
struct Layout {
    let pane: CGRect, inset: CGFloat, visible: CGRect, fit: CGSize, window: CGSize, video: CGSize, drawn: CGRect
}
func layout(_ screen: CGSize, _ keyboard: CGRect?, _ window: MacWindow, streamKeyboard: Bool = true, terminalBar: Bool = false) -> Layout {
    let pane = CGRect(x: 0, y: toolbar, width: screen.width, height: screen.height - toolbar)
    let inset = StreamFit.keyboardInset(pane: pane, keyboard: keyboard, streamKeyboard: streamKeyboard, terminalBar: terminalBar)
    let shown = StreamFit.visible(pane: pane.size, inset: inset)
    let visible = CGRect(origin: .zero, size: shown)
    let fit = StreamFit.fitSize(pane: pane.size, inset: inset)
    let size = window.own ?? fit
    let video = CGSize(width: size.width * backing, height: size.height * backing)
    return Layout(pane: pane, inset: inset, visible: visible, fit: fit, window: size, video: video,
                  drawn: StreamFit.videoRect(in: visible, videoSize: video))
}

/// A touch at `p` in the visible pane, as the input view takes it (zoom off, then StreamFit), as a point of
/// the Mac window.
func macPoint(_ p: CGPoint, _ l: Layout, clamped: Bool = false, zoom: StreamZoom = StreamZoom()) -> CGPoint? {
    let u = zoom.unzoomedPoint(p, in: l.visible.size)
    guard let f = StreamFit.fraction(of: u, in: l.visible, videoSize: l.video, clamped: clamped) else { return nil }
    return CGPoint(x: f.x * l.window.width, y: f.y * l.window.height)
}

/// The mapping of a layout: centre, four corners, four edge midpoints and a known point land where they
/// should in the Mac window; the black bars take no tap and a drag past the edge is clamped; the sprite's
/// inverse puts the pointer back on the touch.
func checkMapping(_ label: String, _ l: Layout) {
    let r = l.drawn, w = l.window
    var ok = true
    let points: [(CGPoint, CGPoint)] = [
        (CGPoint(x: r.midX, y: r.midY), CGPoint(x: w.width / 2, y: w.height / 2)),
        (CGPoint(x: r.minX, y: r.minY), .zero),
        (CGPoint(x: r.maxX, y: r.minY), CGPoint(x: w.width, y: 0)),
        (CGPoint(x: r.minX, y: r.maxY), CGPoint(x: 0, y: w.height)),
        (CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: w.width, y: w.height)),
        (CGPoint(x: r.midX, y: r.minY), CGPoint(x: w.width / 2, y: 0)),
        (CGPoint(x: r.minX, y: r.midY), CGPoint(x: 0, y: w.height / 2)),
        (CGPoint(x: r.maxX, y: r.midY), CGPoint(x: w.width, y: w.height / 2)),
        (CGPoint(x: r.midX, y: r.maxY), CGPoint(x: w.width / 2, y: w.height)),
        (CGPoint(x: r.minX + r.width * 0.25, y: r.minY + r.height * 0.75), CGPoint(x: w.width * 0.25, y: w.height * 0.75)),
    ]
    for (i, (touch, want)) in points.enumerated() {
        // The centre and the known point as taps; the corners and edges, a hair from the frame's edge in
        // floating point, as a drag reaching them.
        let tap = i == 0 || i == points.count - 1
        guard let got = macPoint(touch, l, clamped: !tap), near(got, want, 0.01) else { ok = false; break }
    }
    // A tap just inside each corner is a click there.
    let e: CGFloat = 0.01
    for (touch, want) in [(CGPoint(x: r.minX + e, y: r.minY + e), CGPoint.zero),
                          (CGPoint(x: r.maxX - e, y: r.maxY - e), CGPoint(x: w.width, y: w.height))] {
        guard let got = macPoint(touch, l), near(got, want, 0.05 * max(w.width, w.height) / min(r.width, r.height)) else { ok = false; break }
    }
    check("\(label): centre, corners, edges and a known point map onto the Mac window \(str(w))", ok)
    // The sprite: the fraction's inverse lands back on the touch.
    let touch = CGPoint(x: r.minX + r.width * 0.3, y: r.minY + r.height * 0.6)
    let f = StreamFit.fraction(of: touch, in: l.visible, videoSize: l.video, clamped: false)
    let back = f.flatMap { StreamFit.point(at: $0, in: l.visible, videoSize: l.video) }
    check("\(label): the pointer sprite goes back where the touch was", back.map { near($0, touch, 0.01) } ?? false)
    // A bar, if any.
    if r.minX > 1 {
        let bar = CGPoint(x: r.minX / 2, y: r.midY)
        check("\(label): a tap on the side bar is no click; a drag there clamps to the edge",
              macPoint(bar, l) == nil && macPoint(bar, l, clamped: true).map { near($0.x, 0, 0.01) } == true)
    } else if r.minY > 1 {
        let bar = CGPoint(x: r.midX, y: r.minY / 2)
        check("\(label): a tap on the top bar is no click; a drag there clamps to the edge",
              macPoint(bar, l) == nil && macPoint(bar, l, clamped: true).map { near($0.y, 0, 0.01) } == true)
    }
    // Below the visible pane (under the keyboard) no touch reaches the picture; clamped, the bottom edge.
    if l.inset > 0 {
        let under = CGPoint(x: r.midX, y: l.visible.maxY + l.inset / 2)
        check("\(label): a point under the keyboard is no click", macPoint(under, l) == nil)
    }
}

// MARK: - Each screen × keyboard × window

for screen in screens {
    let full = layout(screen.size, nil, windows[0])
    check("\(screen.name): hiding the keyboard returns the whole pane", full.fit == full.pane.size)
    for keyboard in keyboards {
        let frame = keyboard.frame(screen.size)
        for window in windows {
            let label = "\(screen.name), \(keyboard.name), \(window.name)"
            let l = layout(screen.size, frame, window)
            // What the keyboard takes.
            switch keyboard.docked {
            case .docked:
                let want = l.pane.maxY - frame!.minY
                check("\(label): the docked keyboard takes \(Int(want)) pt from the pane (\(String(format: "%.1f", l.inset)))",
                      near(l.inset, want))
                check("\(label): the Mac window is fitted to the pane above the keyboard, \(str(l.fit))",
                      l.fit.width == l.pane.width.rounded(.down)
                      && l.fit.height == (l.pane.height - want).rounded(.down)
                      && l.fit.height == max(StreamFit.minimumFitHeight, l.pane.height - want).rounded(.down))
            case .notDocked:
                check("\(label): the keyboard takes no height (inset \(String(format: "%.1f", l.inset)))", l.inset == 0)
                check("\(label): the Mac window is fitted to the whole pane, \(str(l.fit))", l.fit == full.fit)
            }
            // The picture: whole (inside the visible pane), as large as fits (touching two opposite edges),
            // centred.
            let v = l.visible, r = l.drawn
            let inside = r.minX >= v.minX - 0.001 && r.minY >= v.minY - 0.001 && r.maxX <= v.maxX + 0.001 && r.maxY <= v.maxY + 0.001
            let fills = near(r.width, v.width, 0.01) || near(r.height, v.height, 0.01)
            let centred = near(r.midX, v.midX, 0.01) && near(r.midY, v.midY, 0.01)
            let aspect = near(r.width / r.height, l.video.width / l.video.height, 0.001)
            check("\(label): the picture \(str(r)) is whole, as large as fits and centred in \(str(v))",
                  inside && fills && centred && aspect)
            if window.own == nil {
                // The Mac took the shape asked: the picture fills the pane above the keyboard edge to edge
                // (within a point of the fit's rounding). Not the full-screen fit squeezed into it.
                check("\(label): the picture fills the visible pane \(str(v)) edge to edge",
                      r.width >= v.width - 1 && r.height >= v.height - 1 && r.height <= v.height + 0.001)
            }
            checkMapping(label, l)
        }
    }
}

// MARK: - The owner's case: iPad 11" sideways, the docked keyboard, a window that takes the size

do {
    let screen = CGSize(width: 1024, height: 768)
    let l = layout(screen, CGRect(x: 0, y: 768 - 346, width: 1024, height: 346), windows[0])
    check("the owner's case: the picture is the pane's full width (\(String(format: "%.1f", l.drawn.width)) of 1024), not about half",
          l.drawn.width >= 1023)
    // What it was: the full-pane fit drawn in the pane above the keyboard.
    let pane = CGSize(width: 1024, height: 768 - toolbar)
    let old = StreamFit.videoRect(in: l.visible, videoSize: CGSize(width: pane.width * 2, height: pane.height * 2))
    check("the owner's case: the old full-pane fit would draw \(String(format: "%.0f", old.width)) pt wide", old.width < 600)
}

do {
    // A turn with the keyboard up: the pane and the keyboard both change, the fit follows.
    let s = CGSize(width: 1366, height: 1024), t = CGSize(width: 1024, height: 1366)
    let a = layout(s, keyboards[1].frame(s), windows[0]), b = layout(t, keyboards[1].frame(t), windows[0])
    check("a turn with the keyboard up re-fits to the new pane above it (\(str(a.fit)) → \(str(b.fit)))",
          a.fit.width == 1366 && b.fit.width == 1024 && near(b.fit.height, (1366 * 0.55 - toolbar).rounded(.down)))
    checkMapping("after the turn, docked keyboard", b)
}

// MARK: - Whose keyboard, the terminal's bar, the bounds

do {
    let s = CGSize(width: 1024, height: 768)
    let k = keyboards[1].frame(s)
    let other = layout(s, k, windows[0], streamKeyboard: false)
    check("a keyboard that is not the stream's (Settings, a sheet, the picker) takes nothing", other.inset == 0 && other.fit == layout(s, nil, windows[0]).fit)
    let plain = layout(s, k, windows[0]), terminal = layout(s, k, windows[0], terminalBar: true)
    check("the terminal's key bar adds \(Int(StreamFit.terminalKeyBar)) pt above the keyboard",
          near(terminal.inset - plain.inset, StreamFit.terminalKeyBar) && StreamFit.terminalKeyBar == 46)
    check("the terminal's bar with no keyboard adds nothing", layout(s, nil, windows[0], terminalBar: true).inset == 0)
    check("the terminal's bar on a zero-height report (a keyboard going) adds nothing",
          layout(s, keyboards[9].frame(s), windows[0], terminalBar: true).inset == 0)
    let pane = CGRect(x: 0, y: 52, width: 1024, height: 300)
    let huge = StreamFit.keyboardInset(pane: pane, keyboard: CGRect(x: 0, y: 0, width: 1024, height: 768), streamKeyboard: true, terminalBar: true)
    check("a keyboard over the whole pane leaves a point of it (\(huge))", huge == 299)
    let short = StreamFit.fitSize(pane: CGSize(width: 1024, height: 300), inset: 250)
    check("a pane above the keyboard shorter than \(Int(StreamFit.minimumFitHeight)) pt still asks for \(Int(StreamFit.minimumFitHeight)) (\(str(short)))",
          short == CGSize(width: 1024, height: 200))
    let tiny = StreamFit.fitSize(pane: CGSize(width: 1024, height: 150), inset: 100)
    check("a pane shorter than that asks for no more than the pane (\(str(tiny)))", tiny == CGSize(width: 1024, height: 150))
    check("no keyboard: the fit is the pane in whole points", StreamFit.fitSize(pane: CGSize(width: 1023.7, height: 715.4), inset: 0) == CGSize(width: 1023, height: 715))
    check("the keyboard's slop is a point either side",
          StreamFit.isDocked(CGRect(x: 1, y: 500, width: 1022, height: 267), under: CGRect(x: 0, y: 52, width: 1024, height: 716))
          && !StreamFit.isDocked(CGRect(x: 2, y: 500, width: 1022, height: 268), under: CGRect(x: 0, y: 52, width: 1024, height: 716))
          && !StreamFit.isDocked(CGRect(x: 0, y: 500, width: 1021.5, height: 268), under: CGRect(x: 0, y: 52, width: 1024, height: 716))
          && !StreamFit.isDocked(CGRect(x: 0, y: 500, width: 1024, height: 266), under: CGRect(x: 0, y: 52, width: 1024, height: 716)))
    check("a pane above a trackpad panel: a keyboard reaching below the pane's bottom is docked under it",
          StreamFit.keyboardInset(pane: CGRect(x: 0, y: 52, width: 1024, height: 566), keyboard: CGRect(x: 0, y: 422, width: 1024, height: 346),
                                  streamKeyboard: true, terminalBar: false) == 196)
    check("a keyboard only under the trackpad panel takes nothing from the pane",
          StreamFit.keyboardInset(pane: CGRect(x: 0, y: 52, width: 1024, height: 566), keyboard: CGRect(x: 0, y: 713, width: 1024, height: 55),
                                  streamKeyboard: true, terminalBar: false) == 0)
    check("no video: no rect, no fraction, no point",
          StreamFit.videoRect(in: CGRect(x: 0, y: 0, width: 100, height: 100), videoSize: .zero) == .zero
          && StreamFit.fraction(of: .zero, in: CGRect(x: 0, y: 0, width: 100, height: 100), videoSize: .zero, clamped: true) == nil
          && StreamFit.point(at: .zero, in: CGRect(x: 0, y: 0, width: 100, height: 100), videoSize: .zero) == nil)
    check("a pane offset in its space: the rect is offset with it",
          StreamFit.videoRect(in: CGRect(x: 10, y: 20, width: 200, height: 100), videoSize: CGSize(width: 100, height: 100))
          == CGRect(x: 60, y: 20, width: 100, height: 100))
    check("the sprite's point is clamped to the frame",
          StreamFit.point(at: CGPoint(x: 1.5, y: -0.2), in: CGRect(x: 0, y: 0, width: 200, height: 100), videoSize: CGSize(width: 200, height: 100))
          == CGPoint(x: 200, y: 0))
}

// MARK: - The zoom composes with the fit, never a second scale at 1×

do {
    let s = CGSize(width: 1024, height: 768)
    let l = layout(s, keyboards[1].frame(s), windows[0])
    let one = StreamZoom()
    check("at 1× the zoom maps a touch onto itself (no second scale)", one.unzoomedPoint(CGPoint(x: 123, y: 45), in: l.visible.size) == CGPoint(x: 123, y: 45))
    var z = StreamZoom()
    z.pinch(factor: 2, from: CGPoint(x: l.visible.midX, y: l.visible.midY), to: CGPoint(x: l.visible.midX, y: l.visible.midY), in: l.visible.size)
    let centre = macPoint(CGPoint(x: l.visible.midX, y: l.visible.midY), l, zoom: z)
    check("at 2× the pane's centre is still the Mac window's centre",
          centre.map { near($0, CGPoint(x: l.window.width / 2, y: l.window.height / 2), 0.5) } ?? false)
    let corner = macPoint(.zero, l, zoom: z)
    check("at 2× the pane's top left is a quarter into the Mac window",
          corner.map { near($0, CGPoint(x: l.window.width / 4, y: l.window.height / 4), 0.5) } ?? false)
}

// MARK: - The frame's right and bottom edges go out just inside them

// A shared window takes [0, 1) and drops a 1, so a touch on the frame's last point (a Fit frame's edge
// against its bar, a Fill picture panned to its edge, a drag pushed past it) goes out below 1 and still on
// the last pixel; a tap on the bar beyond it stays no click; the top left stays 0.
do {
    let rect = CGRect(x: 0, y: 16, width: 864, height: 600)
    let host = CGSize(width: 1440, height: 1000)
    func pixel(_ f: CGPoint?) -> [Int]? { f.map { [Int($0.x * host.width), Int($0.y * host.height)] } }
    let edges: [(String, CGPoint, [Int])] = [
        ("right edge", CGPoint(x: rect.maxX, y: rect.midY), [1439, 500]),
        ("bottom edge", CGPoint(x: rect.midX, y: rect.maxY), [720, 999]),
        ("bottom right corner", CGPoint(x: rect.maxX, y: rect.maxY), [1439, 999]),
        ("top right corner", CGPoint(x: rect.maxX, y: rect.minY), [1439, 0]),
        ("bottom left corner", CGPoint(x: rect.minX, y: rect.maxY), [0, 999]),
        ("top left corner", CGPoint(x: rect.minX, y: rect.minY), [0, 0]),
    ]
    for (name, touch, want) in edges {
        for clamped in [false, true] {
            let f = StreamFit.fraction(of: touch, inVideoRect: rect, clamped: clamped)
            check("a \(clamped ? "drag" : "tap") on the frame's \(name) goes out below 1, on pixel \(want)",
                  f.map { $0.x < 1 && $0.y < 1 && $0.x >= 0 && $0.y >= 0 } == true && pixel(f) == want)
        }
    }
    for (name, touch) in [("right", CGPoint(x: rect.maxX + 0.34, y: rect.midY)),
                          ("bottom", CGPoint(x: rect.midX, y: rect.maxY + 0.34)),
                          ("bottom right", CGPoint(x: rect.maxX + 0.34, y: rect.maxY + 0.34))] {
        check("a tap a third of a point past the \(name) edge, on the bar, is no click",
              StreamFit.fraction(of: touch, inVideoRect: rect, clamped: false) == nil)
        let drag = StreamFit.fraction(of: touch, inVideoRect: rect, clamped: true)
        check("a drag past the \(name) edge stays on the last pixel, below 1",
              drag.map { $0.x < 1 && $0.y < 1 } == true && pixel(drag).map { $0[0] == 1439 || $0[1] == 999 } == true)
    }
    check("an inner point is not moved",
          StreamFit.fraction(of: CGPoint(x: 216, y: 466), inVideoRect: rect, clamped: false) == CGPoint(x: 0.25, y: 0.75))
    check("the largest fraction is below 1 and still the last pixel of a frame up to a million pixels wide",
          StreamFit.lastInside < 1 && Int(StreamFit.lastInside * 999_999) == 999_998 && Int(StreamFit.lastInside * 7680) == 7679)

    // Fill on the open Duo's pane (867 x 635, a 1440 x 1000 Mac): panned to the right edge, the pane's last
    // third of a point is the Mac's last column; at 2x the same.
    let pane = CGSize(width: 867, height: 635)
    let bounds = CGRect(origin: .zero, size: pane)
    let video = CGSize(width: 2880, height: 2000)
    for scale in [CGFloat(1), 2] {
        var zoom = StreamZoom()
        zoom.resized(to: pane)
        zoom.setPicture(video)
        zoom.setFraming(.fill)
        zoom.pinch(factor: scale, from: CGPoint(x: 433, y: 317), to: CGPoint(x: 433, y: 317), in: pane)
        zoom.pinch(factor: 1, from: CGPoint(x: 433, y: 317), to: CGPoint(x: -5000, y: -5000), in: pane)
        let corner = zoom.unzoomedPoint(CGPoint(x: pane.width - 1.0 / 3, y: pane.height - 1.0 / 3), in: pane)
        let f = StreamFit.fraction(of: corner, in: bounds, videoSize: video, clamped: false)
        check("Fill \(Int(scale))x panned to the bottom right: the pane's last point is the Mac's last pixel, below 1 (\(pixel(f) ?? []))",
              f.map { $0.x < 1 && $0.y < 1 } == true && pixel(f) == [1439, 999])
        let past = zoom.unzoomedPoint(CGPoint(x: pane.width + 20, y: pane.height + 20), in: pane)
        let drag = StreamFit.fraction(of: past, in: bounds, videoSize: video, clamped: true)
        check("Fill \(Int(scale))x: a drag past the pane's corner stays on the last pixel, below 1",
              drag.map { $0.x < 1 && $0.y < 1 } == true && pixel(drag) == [1439, 999])
    }
}

// A wide picture aspect-fits the pane. The bars are the aspect remainder and nothing more.
// Applying a keyboard inset refits that same picture to the band above the keyboard, and
// removing the inset restores the open rect. A narrow window covers both areas.
do {
    let pane = CGSize(width: 1366, height: 1024)
    let wide = CGSize(width: 1920, height: 1080)
    let openBounds = CGRect(origin: .zero, size: pane)
    let open = StreamFit.videoRect(in: openBounds, videoSize: wide)
    let fittedHeight = pane.width * wide.height / wide.width
    let bar = (pane.height - fittedHeight) / 2
    check("wide picture aspect-fits the open pane and touches the left and right",
          near(open.minX, 0) && near(open.maxX, pane.width) && near(open.height, fittedHeight)
            && near(open.minY, bar) && near(pane.height - open.maxY, bar) && bar > 1)
    check("the open bars are only the aspect remainder",
          near(open.minY, bar) && open.minY <= bar + 0.001)

    let inset: CGFloat = 340
    let band = StreamFit.visible(pane: pane, inset: inset)
    let docked = StreamFit.videoRect(in: CGRect(origin: .zero, size: band), videoSize: wide)
    let fittedWidth = band.height * wide.width / wide.height
    let side = (band.width - fittedWidth) / 2
    check("wide picture refits when the keyboard inset is applied",
          near(band.height, pane.height - inset) && near(docked.minY, 0) && near(docked.maxY, band.height)
            && near(docked.width, fittedWidth) && near(docked.minX, side) && near(band.width - docked.maxX, side)
            && side > 1)
    check("the keyboard bars are only the aspect remainder",
          near(docked.minX, side) && docked.minX <= side + 0.001)
    let restored = StreamFit.videoRect(in: openBounds, videoSize: wide)
    check("removing the keyboard inset restores the open wide picture", restored == open)

    let onPicture = StreamFit.fraction(of: CGPoint(x: open.midX, y: open.midY), inVideoRect: open, clamped: false)
    let inBar = StreamFit.fraction(of: CGPoint(x: open.midX, y: bar / 2), inVideoRect: open, clamped: false)
    check("a point on the fitted picture maps into the window", onPicture != nil)
    check("a point in the aspect bar sends nothing", inBar == nil)

    let narrow = CGSize(width: 800, height: 1400)
    let openPane = StreamFit.Pane(size: pane, inset: 0)
    let keyPane = StreamFit.Pane(size: pane, inset: inset)
    var live = StreamFit.Transition()
    _ = live.update(pane: openPane, frame: narrow, now: 0)
    let before = live.rect(frame: narrow)
    _ = live.update(pane: keyPane, frame: narrow, now: 0.1)
    let during = live.rect(frame: narrow)
    _ = live.update(pane: openPane, frame: narrow, now: 0.2)
    let after = live.rect(frame: narrow)
    func covers(_ rect: CGRect, _ bounds: CGRect) -> Bool {
        rect.minX <= bounds.minX + 0.001 && rect.minY <= bounds.minY + 0.001
            && rect.maxX >= bounds.maxX - 0.001 && rect.maxY >= bounds.maxY - 0.001
    }
    let aspect = narrow.width / narrow.height
    check("a narrow window covers the open pane and the keyboard band, then restores",
          covers(before, openPane.visibleBounds) && covers(during, keyPane.visibleBounds) && after == before
            && near(before.width / before.height, aspect) && near(during.width / during.height, aspect))
    let beside = StreamFit.fraction(of: CGPoint(x: -4, y: pane.height / 2), inVideoRect: before, clamped: false)
    let onCover = StreamFit.fraction(of: CGPoint(x: pane.width / 2, y: pane.height / 2), inVideoRect: before, clamped: false)
    check("a point on the covered picture maps and a point beside it sends nothing",
          onCover != nil && beside == nil)
    let matched = CGSize(width: pane.width, height: pane.height)
    check("a frame that matches the pane has the same cover and contain",
          StreamFit.coverRect(in: openBounds, videoSize: matched) == StreamFit.videoRect(in: openBounds, videoSize: matched))
}

// iPhone keyboard fit. App-window and full-window panes, three videos, inset 0 then 260 then 0.
// The shown rect covers the visible band (its width included), keeps the video aspect, brings a
// focus frame at the bottom of the video inside the band, maps a point on the rect, and ignores a
// point beside it. Hiding the keyboard returns the inset-0 rect exactly.
do {
    struct Mode { let name: String; let pane: CGSize }
    let modes = [
        Mode(name: "app-window", pane: CGSize(width: 390, height: 500)),
        Mode(name: "full-window", pane: CGSize(width: 390, height: 844)),
    ]
    let videos = [
        CGSize(width: 700, height: 1200),
        CGSize(width: 1600, height: 900),
        CGSize(width: 900, height: 900),
    ]
    let focus = CGRect(x: 0.90, y: 0.92, width: 0.08, height: 0.06)
    func field(_ focus: CGRect, in rect: CGRect) -> CGRect {
        CGRect(x: rect.minX + focus.minX * rect.width, y: rect.minY + focus.minY * rect.height,
               width: focus.width * rect.width, height: focus.height * rect.height)
    }
    func covers(_ rect: CGRect, _ band: CGRect) -> Bool {
        rect.minX <= band.minX + 0.001 && rect.minY <= band.minY + 0.001
            && rect.maxX >= band.maxX - 0.001 && rect.maxY >= band.maxY - 0.001
    }
    func liesInside(_ field: CGRect, _ band: CGRect) -> Bool {
        field.minX >= band.minX - 0.001 && field.minY >= band.minY - 0.001
            && field.maxX <= band.maxX + 0.001 && field.maxY <= band.maxY + 0.001
    }
    print("| Mode | Video | Inset | Rect |")
    print("| --- | --- | ---: | --- |")
    for mode in modes {
        for video in videos {
            let openPane = StreamFit.Pane(size: mode.pane, inset: 0)
            let keyPane = StreamFit.Pane(size: mode.pane, inset: 260)
            var live = StreamFit.Transition()
            _ = live.update(pane: openPane, frame: video, now: 0)
            let open = live.rect(frame: video, focus: focus)
            let openBare = live.rect(frame: video)
            _ = live.update(pane: keyPane, frame: video, now: 0.1)
            let shown = live.rect(frame: video, focus: focus)
            let shownBare = live.rect(frame: video)
            _ = live.update(pane: openPane, frame: video, now: 0.2)
            let hidden = live.rect(frame: video, focus: focus)
            let label = "\(mode.name) \(Int(video.width))×\(Int(video.height))"
            let aspect = video.width / video.height
            func row(_ inset: CGFloat, _ rect: CGRect, _ band: CGRect) {
                let on = CGPoint(x: band.midX, y: band.midY)
                let beside = CGPoint(x: rect.minX - 1, y: band.midY)
                print("| \(mode.name) | \(Int(video.width))×\(Int(video.height)) | \(Int(inset)) | \(str(rect)) |")
                check("\(label) inset \(Int(inset)): the picture covers the band, keeps the aspect, a point on it maps and a point beside it does not",
                      covers(rect, band) && near(rect.width / rect.height, aspect, 0.000_01)
                        && StreamFit.fraction(of: on, inVideoRect: rect, clamped: false) != nil
                        && StreamFit.fraction(of: beside, inVideoRect: rect, clamped: false) == nil)
            }
            row(0, open, openPane.visibleBounds)
            row(260, shown, keyPane.visibleBounds)
            row(0, hidden, openPane.visibleBounds)
            check("\(label): a focus frame at the bottom of the band lies inside after reveal",
                  liesInside(field(focus, in: shown), keyPane.visibleBounds))
            check("\(label): no focus is the open cover, and hiding returns exactly the inset-0 rect",
                  openBare == StreamFit.coverRect(in: openPane.visibleBounds, videoSize: video)
                    && shownBare == StreamFit.coverRect(in: keyPane.visibleBounds, videoSize: video)
                    && open == openBare && hidden == open)
        }
    }
}

print("\(passes) passed, \(fails) failed")
exit(fails == 0 ? 0 : 1)
