import CoreGraphics
import Foundation

private var checks = 0
private var failures = 0

private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    checks += 1
    if !condition() {
        print("FAIL \(message)")
        failures += 1
    }
}

private func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.000_01 }

private func same(_ a: CGRect, _ b: CGRect) -> Bool {
    near(a.minX, b.minX) && near(a.minY, b.minY) && near(a.width, b.width) && near(a.height, b.height)
}

private func dims(_ width: CGFloat, _ height: CGFloat) -> CGSize { CGSize(width: width, height: height) }

private func formatted(_ value: CGFloat) -> String { String(format: "%.2f", value) }

private func describe(_ rect: CGRect) -> String {
    "(\(formatted(rect.minX)), \(formatted(rect.minY))) \(formatted(rect.width)) × \(formatted(rect.height))"
}

private struct Steps {
    var width: CGFloat = 0
    var top: CGFloat = 0
    var narrower = 0
    var previous: CGRect?

    mutating func record(_ rect: CGRect) {
        if let previous {
            width = max(width, abs(rect.width - previous.width))
            top = max(top, abs(rect.minY - previous.minY))
        }
        previous = rect
    }
}

private struct Timeline {
    let name: String
    var transition = StreamFit.Transition()
    var old = Steps()
    var new = Steps()

    init(_ name: String) {
        self.name = name
        print("\n### \(name)\n")
        print("| Time (s) | Event | Before rect (pt) | After rect at start (pt) | After target (pt) | New clicks |")
        print("| --- | --- | ---: | ---: | ---: | --- |")
    }

    @discardableResult
    mutating func event(_ name: String, _ pane: StreamFit.Pane, _ frame: CGSize, at time: Double,
                        awaiting: Bool, animated: Bool, settledFrame: CGSize? = nil) -> CGRect {
        let previous = new.previous
        let animation = transition.update(pane: pane, frame: frame, now: time)
        let baseline = StreamFit.videoRect(in: pane.visibleBounds, videoSize: frame)
        let target = transition.rect(frame: frame)
        let start = StreamFit.animationStart(from: previous ?? .zero, to: target, animate: animation)
        check(transition.acceptsNewPointer == !awaiting, "\(self.name) \(name) click gate")
        check(!same(start, target) == animated, "\(self.name) \(name) rect animation")
        let fitted = StreamFit.coverRect(in: pane.visibleBounds, videoSize: frame)
        check(same(target, fitted), "\(self.name) \(name) picture covers the area that remains")
        if !target.isEmpty, frame.width > 0, frame.height > 0 {
            let bounds = pane.visibleBounds
            check(target.minX <= bounds.minX + 0.000_01 && target.minY <= bounds.minY + 0.000_01
                    && target.maxX >= bounds.maxX - 0.000_01 && target.maxY >= bounds.maxY - 0.000_01,
                  "\(self.name) \(name) picture meets every edge of the visible pane")
            check(near(target.width / target.height, frame.width / frame.height),
                  "\(self.name) \(name) picture keeps the frame's aspect")
        }
        if animated, let previous {
            check(same(start, previous), "\(self.name) \(name) starts with all four presented edges")
        }
        print("| \(formatted(time)) | \(name) | \(describe(baseline)) | \(describe(start)) | \(describe(target)) | \(awaiting ? "drop" : "allow") |")

        old.record(baseline)
        new.record(start)
        // Sample illustrative easing over 15 display ticks (60 Hz, 0.25 s). UIKit uses the actual
        // notification's curve and duration. This model measures geometry, not rendered frame pacing.
        if animated {
            for tick in 1...15 {
                let t = CGFloat(tick) / 15
                let progress = t * t * (3 - 2 * t)
                let rect = CGRect(x: start.minX + (target.minX - start.minX) * progress,
                                  y: start.minY + (target.minY - start.minY) * progress,
                                  width: start.width + (target.width - start.width) * progress,
                                  height: start.height + (target.height - start.height) * progress)
                new.record(rect)
            }
        }
        new.record(target)
        let settledWidth = settledFrame.map { StreamFit.videoRect(in: pane.visibleBounds, videoSize: $0).width }
            ?? pane.visibleBounds.width
        if baseline.width > 0 && baseline.width < settledWidth - 0.000_01 { old.narrower += 1 }
        if target.width > 0 && target.width < settledWidth - 0.000_01 { new.narrower += 1 }
        return target
    }

    func metrics() {
        print("METRIC|\(name)|\(formatted(old.width))|\(formatted(new.width))|\(formatted(old.top))|\(formatted(new.top))|\(old.narrower)|\(new.narrower)")
    }

    func tap(_ point: CGPoint, zoom: StreamZoom, pane: StreamFit.Pane, rect: CGRect) -> CGPoint? {
        guard transition.acceptsNewPointer else { return nil }
        let unzoomed = zoom.unzoomedPoint(point, in: pane.zoomSize)
        return StreamFit.fraction(of: unzoomed, inVideoRect: rect, clamped: false)
    }
}

private func keyboard(_ pane: CGSize, height: CGFloat) -> CGRect {
    CGRect(x: 0, y: pane.height - height, width: pane.width, height: height)
}

private func withKeyboard(_ size: CGSize, _ frame: CGRect?) -> StreamFit.Pane {
    let inset = StreamFit.keyboardInset(pane: CGRect(origin: .zero, size: size), keyboard: frame,
                                       streamKeyboard: true, terminalBar: false)
    return StreamFit.Pane(size: size, inset: inset)
}

private func pixelSize(_ points: CGSize) -> CGSize { dims(points.width * 2, points.height * 2) }

private func checkTaps(_ t: Timeline, pane: StreamFit.Pane, rect: CGRect, host: CGSize) {
    for scale in [CGFloat(1), 2] {
        var zoom = StreamZoom()
        let size = pane.zoomSize
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        zoom.pinch(factor: scale, from: center, to: center, in: size)
        let fractions = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1),
                         CGPoint(x: 1, y: 1), CGPoint(x: 0.5, y: 0.5),
                         CGPoint(x: 0.5, y: 1 - 10 / rect.height)]
        for f in fractions {
            let framePoint = CGPoint(x: rect.minX + f.x * rect.width, y: rect.minY + f.y * rect.height)
            let touch = zoom.zoomedPoint(framePoint, in: size)
            let at = t.tap(touch, zoom: zoom, pane: pane, rect: rect)
            // The frame's right and bottom edges go out just inside them (StreamFit.inside): a shared window
            // drops a 1.
            let want = StreamFit.inside(f)
            check(at.map { $0.x < 1 && $0.y < 1 && near($0.x * host.width, want.x * host.width)
                           && near($0.y * host.height, want.y * host.height) } == true,
                  "\(t.name) \(scale)× tap at \(f) reaches the matching host point")
        }
        let outside = zoom.zoomedPoint(CGPoint(x: rect.minX - 1, y: rect.midY), in: size)
        check(t.tap(outside, zoom: zoom, pane: pane, rect: rect) == nil, "\(t.name) \(scale)× outside the frame")
    }
}

private func showAndHide(_ size: CGSize, height: CGFloat, label: String) {
    let full = withKeyboard(size, nil)
    let shown = withKeyboard(size, keyboard(size, height: height))
    let fullFrame = pixelSize(full.requestedFit)
    let shortFrame = pixelSize(shown.requestedFit)

    var show = Timeline("\(Int(size.width))×\(Int(size.height)) \(label) show")
    show.event("Full window", full, fullFrame, at: 0, awaiting: false, animated: false)
    let oldRect = show.event("Keyboard starts", shown, fullFrame, at: 0.1, awaiting: true, animated: true)
    let nearKeyboard = CGPoint(x: size.width / 2, y: shown.visibleBounds.height - 10)
    check(show.tap(nearKeyboard, zoom: StreamZoom(), pane: shown, rect: oldRect) == nil, "\(show.name) input suppressed")
    show.event("Same-size frame after debounce", shown, fullFrame, at: 0.36, awaiting: true, animated: false)
    let newRect = show.event("Short frame", shown, shortFrame, at: 0.49, awaiting: false, animated: true)
    checkTaps(show, pane: shown, rect: newRect, host: shown.requestedFit)
    check(show.new.narrower == 0, "\(show.name) the picture does not shrink sideways while it refits")
    show.metrics()

    var hide = Timeline("\(Int(size.width))×\(Int(size.height)) \(label) hide")
    hide.event("Short window", shown, shortFrame, at: 0, awaiting: false, animated: false)
    let hideRect = hide.event("Keyboard leaves", full, shortFrame, at: 0.1, awaiting: true, animated: true)
    check(hide.tap(nearKeyboard, zoom: StreamZoom(), pane: full, rect: hideRect) == nil, "\(hide.name) input suppressed")
    hide.event("Same-size frame after debounce", full, shortFrame, at: 0.36, awaiting: true, animated: false)
    let fullRect = hide.event("Full frame", full, fullFrame, at: 0.49, awaiting: false, animated: true)
    checkTaps(hide, pane: full, rect: fullRect, host: full.requestedFit)
    check(hide.new.narrower == 0, "\(hide.name) the picture does not shrink sideways while it refits")
    hide.metrics()
}

for (size, large, medium) in [(dims(1376, 944), CGFloat(464), CGFloat(310)),
                               (dims(1024, 768), 346, 230), (dims(1032, 1288), 580, 386),
                               (dims(768, 1024), 461, 307)] {
    showAndHide(size, height: large, label: "45% docked")
    showAndHide(size, height: medium, label: "30% docked")
    showAndHide(size, height: 70, label: "70 pt bar")
}

let landscape = dims(1376, 944)
let open = withKeyboard(landscape, nil)
let docked = withKeyboard(landscape, keyboard(landscape, height: 464))
let full = pixelSize(open.requestedFit)
let short = pixelSize(docked.requestedFit)

// An exact-fit capture fills the visible pane even at the edges of the allowed pan.
var zoomTransition = StreamFit.Transition()
zoomTransition.update(pane: docked, frame: short, now: 0)
let settled = zoomTransition.rect(frame: short)
let visible = docked.visibleBounds
let corners = [CGPoint(x: visible.minX, y: visible.minY), CGPoint(x: visible.maxX, y: visible.minY),
               CGPoint(x: visible.minX, y: visible.maxY), CGPoint(x: visible.maxX, y: visible.maxY)]
for scale: CGFloat in [2, 5] {
    for extreme in corners {
        var zoom = StreamZoom()
        let openSize = open.zoomSize
        let center = CGPoint(x: openSize.width / 2, y: openSize.height / 2)
        zoom.pinch(factor: scale, from: center, to: center, in: openSize)
        zoom.resized(to: docked.zoomSize)
        let far = CGPoint(x: (extreme.x - visible.midX) * 20, y: (extreme.y - visible.midY) * 20)
        zoom.pinch(factor: 1, from: .zero, to: far, in: docked.zoomSize)
        for corner in corners {
            let point = zoom.unzoomedPoint(corner, in: docked.zoomSize)
            check(StreamFit.fraction(of: point, inVideoRect: settled, clamped: false) != nil,
                  "\(scale)× pan toward \(extreme) covers visible corner \(corner)")
        }
    }
}

private var reverseShow = Timeline("Show → hide before refit")
reverseShow.event("Full", open, full, at: 0, awaiting: false, animated: false)
reverseShow.event("Show", docked, full, at: 0.1, awaiting: true, animated: true)
reverseShow.event("Hide", open, full, at: 0.2, awaiting: false, animated: true)
reverseShow.event("Previous deadline passes", open, full, at: 1.2, awaiting: false, animated: false)
reverseShow.metrics()

private var reverseHide = Timeline("Hide → show before refit")
reverseHide.event("Short", docked, short, at: 0, awaiting: false, animated: false)
reverseHide.event("Hide", open, short, at: 0.1, awaiting: true, animated: true)
reverseHide.event("Show", docked, short, at: 0.2, awaiting: false, animated: true)
reverseHide.metrics()

private var toggles = Timeline("Show → hide → show")
toggles.event("Full", open, full, at: 0, awaiting: false, animated: false)
toggles.event("Show", docked, full, at: 0.1, awaiting: true, animated: true)
toggles.event("Hide", open, full, at: 0.4, awaiting: false, animated: true)
toggles.event("Show again", docked, full, at: 0.8, awaiting: true, animated: true)
toggles.event("First deadline passes", docked, full, at: 1.1, awaiting: true, animated: false)
toggles.event("Short frame", docked, short, at: 1.3, awaiting: false, animated: true)
toggles.metrics()

let portrait = dims(1032, 1288)
let portraitDocked = withKeyboard(portrait, keyboard(portrait, height: 464))
let upright = pixelSize(portraitDocked.requestedFit)
private var rotation = Timeline("Rotate with keyboard up")
rotation.event("Landscape frame", docked, short, at: 0, awaiting: false, animated: false)
rotation.event("Portrait pane", portraitDocked, short, at: 0.1, awaiting: true, animated: true)
rotation.event("Portrait frame", portraitDocked, upright, at: 0.5, awaiting: false, animated: true)
rotation.metrics()

private var nonDocked = Timeline("Floating and split")
nonDocked.event("Full", open, full, at: 0, awaiting: false, animated: false)
let floating = CGRect(x: 600, y: 550, width: 400, height: 300)
let split = CGRect(x: 0, y: 550, width: landscape.width, height: 300)
nonDocked.event("Floating", withKeyboard(landscape, floating), full, at: 0.1, awaiting: false, animated: false)
nonDocked.event("Split", withKeyboard(landscape, split), full, at: 0.4, awaiting: false, animated: false)
check(near(nonDocked.new.width, 0) && near(nonDocked.new.top, 0), "\(nonDocked.name) no rect change")
nonDocked.metrics()

private var delayed = Timeline("Delayed show")
delayed.event("Full", open, full, at: 0, awaiting: false, animated: false)
delayed.event("Show", docked, full, at: 0.1, awaiting: true, animated: true)
delayed.event("Old frame at 1.2 s (no narrow-then-widen)", docked, full, at: 1.3, awaiting: true, animated: false)
delayed.event("Old frame just before deadline", docked, full, at: 2.09, awaiting: true, animated: false)
delayed.event("Deadline, same frame", docked, full, at: 2.1, awaiting: false, animated: false)
delayed.event("Late short frame", docked, short, at: 2.4, awaiting: false, animated: true)
delayed.metrics()

private var delayedHide = Timeline("Delayed hide")
delayedHide.event("Short", docked, short, at: 0, awaiting: false, animated: false)
delayedHide.event("Hide", open, short, at: 0.1, awaiting: true, animated: true)
delayedHide.event("Old frame at 1.2 s", open, short, at: 1.3, awaiting: true, animated: false)
delayedHide.event("Deadline, same frame", open, short, at: 2.1, awaiting: false, animated: false)
delayedHide.event("Late full frame", open, full, at: 2.4, awaiting: false, animated: true)
delayedHide.metrics()

private var slowResponder = Timeline("1.2 s responder settles without narrow-then-widen")
slowResponder.event("Full", open, full, at: 0, awaiting: false, animated: false)
slowResponder.event("Show", docked, full, at: 0.1, awaiting: true, animated: true)
slowResponder.event("Still waiting at 1.2 s", docked, full, at: 1.2, awaiting: true, animated: false)
slowResponder.event("Short frame at 1.3 s", docked, short, at: 1.3, awaiting: false, animated: true)
check(slowResponder.new.narrower == 0, "1.2 s responder never narrows before widening")
slowResponder.metrics()

private var minimum = Timeline("Mac minimum height")
let refused = pixelSize(dims(1376, 650))
minimum.event("Full", open, full, at: 0, awaiting: false, animated: false)
minimum.event("Show", docked, full, at: 0.1, awaiting: true, animated: true, settledFrame: refused)
let minimumRect = minimum.event("Taller frame", docked, refused, at: 0.47, awaiting: false, animated: true, settledFrame: refused)
checkTaps(minimum, pane: docked, rect: minimumRect, host: dims(1376, 650))
minimum.metrics()

private var fixedWindow = Timeline("Unanswered refit and later toggles")
fixedWindow.event("Fixed window", open, refused, at: 0, awaiting: false, animated: false, settledFrame: refused)
fixedWindow.event("First show", docked, refused, at: 0.1, awaiting: true, animated: true, settledFrame: refused)
fixedWindow.event("Deadline, same frame", docked, refused, at: 2.1, awaiting: false, animated: false, settledFrame: refused)
fixedWindow.event("Hide without another wait", open, refused, at: 2.4, awaiting: false, animated: true, settledFrame: refused)
fixedWindow.event("Show without another wait", docked, refused, at: 2.8, awaiting: false, animated: true, settledFrame: refused)
fixedWindow.event("Changed frame", docked, short, at: 3.1, awaiting: false, animated: false)
fixedWindow.event("Hide waits again", open, short, at: 3.5, awaiting: true, animated: true)
fixedWindow.event("Full frame", open, full, at: 3.9, awaiting: false, animated: true)
fixedWindow.metrics()

var narrow = StreamFit.Transition()
let tall = dims(500, 900)
narrow.update(pane: open, frame: tall, now: 0)
narrow.update(pane: docked, frame: tall, now: 0.1)
let narrowRect = narrow.rect(frame: tall)
let tallCover = StreamFit.coverRect(in: docked.visibleBounds, videoSize: tall)
check(same(narrowRect, tallCover),
      "a tall capture covers the area above the keyboard while the refit is in flight")

var transition = StreamFit.Transition()
transition.update(pane: open, frame: full, now: 0)
transition.update(pane: docked, frame: full, now: 0.1)
transition.update(pane: docked, frame: .zero, now: 0.4)
check(!transition.acceptsNewPointer && transition.deadline == 2.1, "zero size is not a new frame")
transition.update(pane: open, frame: dims(full.width, full.height + 1), now: 0.5)
check(transition.acceptsNewPointer, "pixel rounding on a rapid reversal")
transition.update(pane: docked, frame: full, now: 0.6)
transition.update(pane: docked, frame: dims(full.width - 2, full.height), now: 0.7)
check(transition.acceptsNewPointer, "a changed capture size acknowledges the refit")

// No gratuitous Phase-1 upward nudge: a letterboxed portrait frame preserves its pre-change top
// edge while waiting on both show and hide.
do {
    let portraitOpen = withKeyboard(portrait, nil)
    let portraitShort = withKeyboard(portrait, keyboard(portrait, height: 454))
    let tallFrame = dims(640, 742)
    let shortFrame = dims(640, 500)
    var showNoNudge = StreamFit.Transition()
    showNoNudge.update(pane: portraitOpen, frame: tallFrame, now: 0)
    let beforeShow = showNoNudge.rect(frame: tallFrame)
    showNoNudge.update(pane: portraitShort, frame: tallFrame, now: 0.1)
    let duringShow = showNoNudge.rect(frame: tallFrame)
    check(same(beforeShow, StreamFit.coverRect(in: portraitOpen.visibleBounds, videoSize: tallFrame))
            && same(duringShow, StreamFit.coverRect(in: portraitShort.visibleBounds, videoSize: tallFrame)),
          "1x show refits the picture to the area above the keyboard")

    var hideNoNudge = StreamFit.Transition()
    hideNoNudge.update(pane: portraitShort, frame: shortFrame, now: 0)
    let beforeHide = hideNoNudge.rect(frame: shortFrame)
    hideNoNudge.update(pane: portraitOpen, frame: shortFrame, now: 0.1)
    let duringHide = hideNoNudge.rect(frame: shortFrame)
    check(same(beforeHide, StreamFit.coverRect(in: portraitShort.visibleBounds, videoSize: shortFrame))
            && same(duringHide, StreamFit.coverRect(in: portraitOpen.visibleBounds, videoSize: shortFrame)),
          "1x hide refits the picture to the full pane")
}

// Reversing back to an already-settled pane clears the wait immediately, even when the frame is
// grid-snapped (e.g. iTerm2 character rows) and fails the strict 2 px aspect tolerance.
do {
    let portraitOpen = withKeyboard(portrait, nil)
    let portraitShort = withKeyboard(portrait, keyboard(portrait, height: 454))
    let gridSnapped = dims(640, 486)
    var grid = StreamFit.Transition()
    grid.update(pane: portraitOpen, frame: dims(640, 742), now: 0)
    grid.update(pane: portraitShort, frame: dims(640, 742), now: 0.1)
    grid.update(pane: portraitShort, frame: gridSnapped, now: 0.25)
    check(grid.acceptsNewPointer && grid.deadline == nil, "grid-snapped frame settles docked pane")
    grid.update(pane: portraitOpen, frame: gridSnapped, now: 1.0)
    check(!grid.acceptsNewPointer && grid.deadline != nil, "hiding waits for taller grid-snapped frame")
    grid.update(pane: portraitShort, frame: gridSnapped, now: 1.12)
    check(grid.acceptsNewPointer && grid.deadline == nil,
          "rapid reversal back to already-settled grid-snapped pane clears wait immediately")
}

// An unanswered timeout on a small hardware bar (54 pt) does not prevent waiting when the full
// docked keyboard (454 pt) asks for a much shorter window.
do {
    let portraitOpen = withKeyboard(portrait, nil)
    let portraitBar = withKeyboard(portrait, keyboard(portrait, height: 54))
    let portraitDockedFull = withKeyboard(portrait, keyboard(portrait, height: 454))
    let tallFrame = dims(640, 742)
    var bar = StreamFit.Transition()
    bar.update(pane: portraitOpen, frame: tallFrame, now: 0)
    bar.update(pane: portraitBar, frame: tallFrame, now: 0.1)
    bar.update(pane: portraitBar, frame: tallFrame, now: 2.2)
    check(bar.acceptsNewPointer, "hardware bar times out and settles")
    bar.update(pane: portraitOpen, frame: tallFrame, now: 2.5)
    check(bar.acceptsNewPointer, "hiding bar does not wait again")
    bar.update(pane: portraitDockedFull, frame: tallFrame, now: 3.0)
    check(!bar.acceptsNewPointer && bar.deadline != nil,
          "full docked keyboard asks for a shorter fit than the timed-out bar, so it still waits")
}

// Stale pre-rotation docked keyboard detection prevents spurious inset-0 viewports on rotation.
do {
    let portraitScreen = dims(1032, 1376)
    let landscapeScreen = dims(1376, 1032)
    let portraitKb = CGRect(x: 0, y: 922, width: 1032, height: 454)
    let landscapeKb = CGRect(x: 0, y: 691, width: 1376, height: 341)
    let floatingKb = CGRect(x: 310, y: 900, width: 412, height: 300)
    check(StreamFit.isStaleRotatedDockedKeyboard(portraitKb, keyboardScreen: portraitScreen,
                                                 currentScreen: landscapeScreen, streamKeyboard: true),
          "docked portrait keyboard is stale immediately after rotating to landscape")
    check(!StreamFit.isStaleRotatedDockedKeyboard(landscapeKb, keyboardScreen: landscapeScreen,
                                                  currentScreen: landscapeScreen, streamKeyboard: true),
          "fresh landscape keyboard is not stale")
    check(!StreamFit.isStaleRotatedDockedKeyboard(floatingKb, keyboardScreen: portraitScreen,
                                                  currentScreen: landscapeScreen, streamKeyboard: true),
          "floating keyboard is not a stale docked keyboard")
    check(!StreamFit.isStaleRotatedDockedKeyboard(nil, keyboardScreen: nil,
                                                  currentScreen: landscapeScreen, streamKeyboard: true),
          "hidden keyboard is not stale")
    check(!StreamFit.isStaleRotatedDockedKeyboard(portraitKb, keyboardScreen: portraitScreen,
                                                  currentScreen: landscapeScreen, streamKeyboard: false),
          "foreign keyboard is not stale")
}

// The host's downsampled path rounds 1024 × 422 pt at 0.25× down to even 256 × 104 px.
let compactSize = dims(1024, 768)
let compactOpen = withKeyboard(compactSize, nil)
let compactDocked = withKeyboard(compactSize, keyboard(compactSize, height: 346))
let compactFrame = dims(256, 104)
var compact = StreamFit.Transition()
compact.update(pane: compactDocked, frame: compactFrame, now: 0)
compact.update(pane: compactOpen, frame: compactFrame, now: 0.1)
compact.update(pane: compactDocked, frame: compactFrame, now: 0.2)
check(compact.acceptsNewPointer, "a downsampled even-size frame settles immediately when the docked keyboard returns")
var compactFresh = StreamFit.Transition()
compactFresh.update(pane: compactOpen, frame: compactFrame, now: 0)
compactFresh.update(pane: compactDocked, frame: compactFrame, now: 0.1)
check(compactFresh.acceptsNewPointer, "a downsampled even-size frame matching the docked aspect settles immediately even without prior settled state")

var panned = StreamZoom()
let center = CGPoint(x: docked.zoomSize.width / 2, y: docked.zoomSize.height / 2)
panned.pinch(factor: 5, from: center, to: CGPoint(x: center.x, y: -2 * docked.zoomSize.height), in: docked.zoomSize)
var waitingToGrow = StreamFit.Transition()
waitingToGrow.update(pane: docked, frame: short, now: 0)
waitingToGrow.update(pane: open, frame: short, now: 0.1)
let stillVisible = waitingToGrow.rect(frame: short, zoom: panned)
panned.resized(to: open.zoomSize)
check(near(panned.zoomedPoint(CGPoint(x: 0, y: stillVisible.maxY), in: open.zoomSize).y, open.zoomSize.height),
      "the short picture covers the viewport when hiding the keyboard at the bottom pan limit")

// At the bottom pan limit, the transformed top approaches zero continuously
// as a short frame crosses from too short to covering the enlarged pane.
let threshold = open.zoomSize.height / short.height * 2
func waitingBottom(at scale: CGFloat) -> CGFloat {
    var zoom = StreamZoom()
    zoom.pinch(factor: scale, from: .zero, to: CGPoint(x: 0, y: -10_000), in: open.zoomSize)
    let rect = waitingToGrow.rect(frame: short, zoom: zoom)
    return zoom.zoomedPoint(CGPoint(x: 0, y: rect.maxY), in: open.zoomSize).y
}
let shorterBottom = waitingBottom(at: threshold - 0.0005)
let tallerBottom = waitingBottom(at: threshold + 0.0005)
check(abs(shorterBottom - tallerBottom) < 2 && near(tallerBottom, open.zoomSize.height),
      "pinching across viewport coverage keeps the displayed bottom continuous")

// A valid replacement description can arrive while its first usable keyframe is stalled.
var stalled = StreamFit.Transition()
stalled.update(pane: open, frame: full, now: 0)
stalled.update(pane: docked, frame: full, now: 0.1)
stalled.replacementPending = true
stalled.update(pane: docked, frame: full, now: 2.2)
check(!stalled.acceptsNewPointer && stalled.deadline == 2.1,
      "known replacement keeps its image and gate after the fixed-window timeout")
stalled.update(pane: open, frame: full, now: 2.3)
check(!stalled.acceptsNewPointer, "a reversal to the retained size still waits for the known keyframe")
stalled.replacementPending = false
stalled.update(pane: open, frame: short, now: 2.5)
check(stalled.acceptsNewPointer, "a usable replacement ends the decoder wait")

let instant = StreamFit.animationStart(from: CGRect(x: 0, y: 0, width: 1032, height: 1288),
                                      to: portraitDocked.visibleBounds, animate: false)
check(same(instant, portraitDocked.visibleBounds), "Reduce Motion applies the refit immediately")

// Pinching during an in-flight format replacement interpolates BOTH origin and size ratio
// monotonically instead of snapping width/height immediately to the destination.
do {
    let targetAt1x = CGRect(x: 0, y: 0, width: 1000, height: 500)
    let startAt1x = CGRect(x: 0, y: 120, width: 1000, height: 750) // ratio (1.0, 1.5), originDelta (0, 120)
    let originDelta = CGPoint(x: startAt1x.minX - targetAt1x.minX, y: startAt1x.minY - targetAt1x.minY)
    let sizeRatio = CGSize(width: startAt1x.width / targetAt1x.width, height: startAt1x.height / targetAt1x.height)
    let targetAt2x = CGRect(x: -200, y: -50, width: 2000, height: 1000)

    let atStart = StreamFit.continuedAnimationRect(target: targetAt2x, animationTargetSize: targetAt1x.size,
                                                   originDelta: originDelta, startSizeRatio: sizeRatio, progress: 0)
    check(near(atStart.minY, -50 + 240) && near(atStart.height, 1500) && near(atStart.width, 2000),
          "continuedAnimationRect at u=0 preserves full origin offset and in-flight height ratio")

    let atMid = StreamFit.continuedAnimationRect(target: targetAt2x, animationTargetSize: targetAt1x.size,
                                                 originDelta: originDelta, startSizeRatio: sizeRatio, progress: 0.5)
    check(near(atMid.minY, -50 + 60) && near(atMid.height, 1125) && near(atMid.width, 2000),
          "continuedAnimationRect at u=0.5 interpolates both origin and height smoothly")

    let atEnd = StreamFit.continuedAnimationRect(target: targetAt2x, animationTargetSize: targetAt1x.size,
                                                 originDelta: originDelta, startSizeRatio: sizeRatio, progress: 1)
    check(same(atEnd, targetAt2x), "continuedAnimationRect at u=1 converges exactly to destination")

    // Width ratio also interpolates when a narrow window widens during replacement.
    let wideRatio = CGSize(width: 0.6, height: 1.0)
    let wideMid = StreamFit.continuedAnimationRect(target: targetAt2x, animationTargetSize: targetAt1x.size,
                                                   originDelta: .zero, startSizeRatio: wideRatio, progress: 0.5)
    check(near(wideMid.width, 1800) && near(wideMid.height, 1000),
          "continuedAnimationRect interpolates width ratio as well as height ratio")
}

// SampleGate serializes replacement batches, prevents cross-grant / stale-format enqueues,
// preserves FIFO delta order, and triggers overflow recovery when main stalls.
do {
    var gate = StreamFit.SampleGate<String>()
    check(gate.accept("live-0", bytes: 100) == .enqueueNow, "accept without pending batch enqueues immediately")

    // 1) Replacement keyframe followed immediately by P-frame deltas drains in strict FIFO order.
    let g1 = gate.beginNewFormat()
    let deferredRes = gate.deferReplacement("K1", bytes: 4000)
    check(deferredRes == .buffered(g1) && gate.hasPendingBatch && gate.pendingCount == 1,
          "deferReplacement holds keyframe for current format generation")
    check(gate.accept("D1", bytes: 1000) == .buffered, "delta 1 buffers behind replacement keyframe")
    check(gate.accept("D2", bytes: 1000) == .buffered, "delta 2 buffers behind delta 1")
    check(gate.pendingCount == 3 && gate.pendingBytes == 6000, "pending counts and bytes accumulate")
    let drained = gate.drain(for: g1)
    check(drained == ["K1", "D1", "D2"] && !gate.hasPendingBatch,
          "matching layout ack drains keyframe and deltas in strict FIFO order")
    check(gate.accept("D3", bytes: 1000) == .enqueueNow, "subsequent deltas enqueue immediately after drain")

    // 2) Grant clear during a pending drain invalidates old grant batch and rejects stale ack.
    let g2 = gate.beginNewFormat()
    check(gate.deferReplacement("OLD_K", bytes: 2000) == .buffered(g2), "deferReplacement buffers grant batch")
    _ = gate.accept("OLD_D1", bytes: 500)
    let newGrant = gate.beginNewGrant()
    check(newGrant.grant == g2.grant + 1 && !gate.hasPendingBatch,
          "beginNewGrant advances grant generation and drops old pending samples")
    check(gate.drain(for: g2) == nil, "stale grant layout ack drains nothing after clear")

    // 3) Newer format superseding an older replacement rejects the earlier format's ack.
    let f1 = gate.beginNewFormat()
    check(gate.deferReplacement("F1_K", bytes: 2000) == .buffered(f1), "f1 buffers")
    let f2 = gate.beginNewFormat()
    check(gate.deferReplacement("F2_K", bytes: 2000) == .buffered(f2), "f2 buffers")
    check(gate.drain(for: f1) == nil && gate.hasPendingBatch,
          "earlier format ack cannot consume a newer format's replacement batch")
    check(gate.drain(for: f2) == ["F2_K"], "newer format ack drains its own batch")

    // 4) Frame count overflow triggers recovery and invalidates stalled ack.
    let fCount = gate.beginNewFormat()
    check(gate.deferReplacement("K", bytes: 100) == .buffered(fCount), "fCount buffers")
    for i in 1..<StreamFit.SampleGate<String>.maxPendingSamples {
        check(gate.accept("D\(i)", bytes: 100) == .buffered, "sample \(i) fits within frame cap")
    }
    check(gate.accept("OVERFLOW", bytes: 100) == .overflow && !gate.hasPendingBatch,
          "exceeding maxPendingSamples triggers overflow and drops batch")
    check(gate.drain(for: fCount) == nil && gate.generation != fCount,
          "overflow invalidates the stalled generation")

    // 5) Byte budget overflow triggers recovery even below frame count limit.
    let fBytes = gate.beginNewFormat()
    check(gate.deferReplacement("BIG_K", bytes: StreamFit.SampleGate<String>.maxPendingBytes - 1024) == .buffered(fBytes),
          "near-cap IDR buffers")
    check(gate.accept("BIG_D", bytes: 2048) == .overflow && !gate.hasPendingBatch,
          "exceeding maxPendingBytes triggers overflow recovery")
    check(gate.drain(for: fBytes) == nil && gate.generation != fBytes,
          "byte overflow invalidates the stalled generation")

    // 6) Oversized first IDR itself enforces maxPendingBytes (wire accepts up to 32 MiB).
    let fExact = gate.beginNewFormat()
    check(gate.deferReplacement("EXACT_CAP", bytes: StreamFit.SampleGate<String>.maxPendingBytes) == .buffered(fExact),
          "first IDR at exact maxPendingBytes is accepted")
    check(gate.drain(for: fExact) == ["EXACT_CAP"], "exact-cap IDR drains")
    let fHuge = gate.beginNewFormat()
    let hugeRes = gate.deferReplacement("HUGE_IDR", bytes: StreamFit.SampleGate<String>.maxPendingBytes + 1)
    if case .overflow(let overflowGen) = hugeRes {
        check(overflowGen != fHuge && gate.generation == overflowGen,
              "oversized first IDR advances generation on overflow")
    } else {
        check(false, "oversized first IDR must trigger overflow instead of buffering")
    }
    check(!gate.hasPendingBatch && gate.pendingCount == 0 && gate.pendingBytes == 0,
          "oversized first IDR retains zero samples and zero bytes")
    check(gate.drain(for: fHuge) == nil && gate.drain(for: gate.generation) == nil,
          "oversized first IDR cannot be drained")
}

// iPhone keyboard fit. The same rect rules as keyboard-fit: app-window 390×500 and full-window
// 390×844, videos 700×1200, 1600×900 and 900×900, inset 0 then 260 then 0.
do {
    struct Mode { let name: String; let pane: CGSize }
    let modes = [
        Mode(name: "app-window", pane: dims(390, 500)),
        Mode(name: "full-window", pane: dims(390, 844)),
    ]
    let videos = [dims(700, 1200), dims(1600, 900), dims(900, 900)]
    let focus = CGRect(x: 0.90, y: 0.92, width: 0.08, height: 0.06)
    func field(_ focus: CGRect, in rect: CGRect) -> CGRect {
        CGRect(x: rect.minX + focus.minX * rect.width, y: rect.minY + focus.minY * rect.height,
               width: focus.width * rect.width, height: focus.height * rect.height)
    }
    func covers(_ rect: CGRect, _ band: CGRect) -> Bool {
        rect.minX <= band.minX + 0.000_01 && rect.minY <= band.minY + 0.000_01
            && rect.maxX >= band.maxX - 0.000_01 && rect.maxY >= band.maxY - 0.000_01
    }
    func liesInside(_ field: CGRect, _ band: CGRect) -> Bool {
        field.minX >= band.minX - 0.000_01 && field.minY >= band.minY - 0.000_01
            && field.maxX <= band.maxX + 0.000_01 && field.maxY <= band.maxY + 0.000_01
    }
    print("\n### iPhone keyboard fit\n")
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
                print("| \(mode.name) | \(Int(video.width))×\(Int(video.height)) | \(Int(inset)) | \(describe(rect)) |")
                check(covers(rect, band) && near(rect.width / rect.height, aspect)
                        && StreamFit.fraction(of: on, inVideoRect: rect, clamped: false) != nil
                        && StreamFit.fraction(of: beside, inVideoRect: rect, clamped: false) == nil,
                      "\(label) inset \(Int(inset)) covers the band, keeps the aspect, and maps only a point on the rect")
            }
            row(0, open, openPane.visibleBounds)
            row(260, shown, keyPane.visibleBounds)
            row(0, hidden, openPane.visibleBounds)
            check(liesInside(field(focus, in: shown), keyPane.visibleBounds),
                  "\(label) focus frame at the bottom of the band lies inside after reveal")
            check(same(openBare, StreamFit.coverRect(in: openPane.visibleBounds, videoSize: video))
                    && same(shownBare, StreamFit.coverRect(in: keyPane.visibleBounds, videoSize: video))
                    && same(open, openBare) && same(hidden, open),
                  "\(label) no focus is the open cover, and hiding returns exactly the inset-0 rect")
        }
    }
}

print("\nkeyboard-transition: \(checks - failures)/\(checks) checks passed")
if failures != 0 { exit(1) }
