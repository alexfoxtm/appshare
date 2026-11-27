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
        let start: CGRect
        if animation, let previous, !previous.isEmpty, !target.isEmpty {
            start = StreamFit.animationStart(from: previous, to: target)
        } else {
            start = target
        }
        check(transition.acceptsNewPointer == !awaiting, "\(self.name) \(name) click gate")
        check(!same(start, target) == animated, "\(self.name) \(name) rect animation")
        if awaiting {
            let scale = min(pane.size.width / frame.width, pane.size.height / frame.height)
            let width = frame.width * scale
            let expected = CGRect(x: (pane.size.width - width) / 2, y: 0, width: width, height: frame.height * scale)
            check(same(target, expected), "\(self.name) \(name) top-anchored full-pane fit")
        } else {
            check(same(target, baseline), "\(self.name) \(name) settled TB-21 rule")
            if !target.isEmpty {
                check(target.minY >= -0.000_01 && target.maxY <= pane.visibleBounds.maxY + 0.000_01,
                      "\(self.name) \(name) whole frame in the visible pane")
            }
        }
        if animated, let previous {
            check(near(start.width, previous.width) && near(start.minY, previous.minY) && near(start.minX, previous.minX),
                  "\(self.name) \(name) starts at the prior width and position")
            check(near(start.width / start.height, target.width / target.height),
                  "\(self.name) \(name) preserves the incoming frame's aspect ratio")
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
            check(at.map { near($0.x * host.width, f.x * host.width) && near($0.y * host.height, f.y * host.height) } == true,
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
    let oldRect = show.event("Keyboard starts", shown, fullFrame, at: 0.1, awaiting: true, animated: false)
    let nearKeyboard = CGPoint(x: size.width / 2, y: shown.visibleBounds.height - 10)
    check(show.tap(nearKeyboard, zoom: StreamZoom(), pane: shown, rect: oldRect) == nil, "\(show.name) input suppressed")
    show.event("Same-size frame after debounce", shown, fullFrame, at: 0.36, awaiting: true, animated: false)
    let newRect = show.event("Short frame", shown, shortFrame, at: 0.49, awaiting: false, animated: false)
    checkTaps(show, pane: shown, rect: newRect, host: shown.requestedFit)
    check(near(show.new.width, 0) && near(show.new.top, 0), "\(show.name) zero width and top steps")
    show.metrics()

    var hide = Timeline("\(Int(size.width))×\(Int(size.height)) \(label) hide")
    hide.event("Short window", shown, shortFrame, at: 0, awaiting: false, animated: false)
    let hideRect = hide.event("Keyboard leaves", full, shortFrame, at: 0.1, awaiting: true, animated: false)
    check(hide.tap(nearKeyboard, zoom: StreamZoom(), pane: full, rect: hideRect) == nil, "\(hide.name) input suppressed")
    hide.event("Same-size frame after debounce", full, shortFrame, at: 0.36, awaiting: true, animated: false)
    let fullRect = hide.event("Full frame", full, fullFrame, at: 0.49, awaiting: false, animated: false)
    checkTaps(hide, pane: full, rect: fullRect, host: full.requestedFit)
    check(near(hide.new.width, 0) && near(hide.new.top, 0), "\(hide.name) zero width and top steps")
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
reverseShow.event("Show", docked, full, at: 0.1, awaiting: true, animated: false)
reverseShow.event("Hide", open, full, at: 0.2, awaiting: false, animated: false)
reverseShow.event("Previous deadline passes", open, full, at: 1.2, awaiting: false, animated: false)
reverseShow.metrics()

private var reverseHide = Timeline("Hide → show before refit")
reverseHide.event("Short", docked, short, at: 0, awaiting: false, animated: false)
reverseHide.event("Hide", open, short, at: 0.1, awaiting: true, animated: false)
reverseHide.event("Show", docked, short, at: 0.2, awaiting: false, animated: false)
reverseHide.metrics()

private var toggles = Timeline("Show → hide → show")
toggles.event("Full", open, full, at: 0, awaiting: false, animated: false)
toggles.event("Show", docked, full, at: 0.1, awaiting: true, animated: false)
toggles.event("Hide", open, full, at: 0.4, awaiting: false, animated: false)
toggles.event("Show again", docked, full, at: 0.8, awaiting: true, animated: false)
toggles.event("First deadline passes", docked, full, at: 1.1, awaiting: true, animated: false)
toggles.event("Short frame", docked, short, at: 1.3, awaiting: false, animated: false)
toggles.metrics()

let portrait = dims(1032, 1288)
let portraitDocked = withKeyboard(portrait, keyboard(portrait, height: 464))
let upright = pixelSize(portraitDocked.requestedFit)
private var rotation = Timeline("Rotate with keyboard up")
rotation.event("Landscape frame", docked, short, at: 0, awaiting: false, animated: false)
rotation.event("Portrait pane", portraitDocked, short, at: 0.1, awaiting: true, animated: true)
rotation.event("Portrait frame", portraitDocked, upright, at: 0.5, awaiting: false, animated: false)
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
delayed.event("Show", docked, full, at: 0.1, awaiting: true, animated: false)
delayed.event("Old frame", docked, full, at: 1.09, awaiting: true, animated: false)
delayed.event("Deadline, same frame", docked, full, at: 1.1, awaiting: false, animated: true)
delayed.event("Late short frame", docked, short, at: 1.4, awaiting: false, animated: true)
delayed.metrics()

private var delayedHide = Timeline("Delayed hide")
delayedHide.event("Short", docked, short, at: 0, awaiting: false, animated: false)
delayedHide.event("Hide", open, short, at: 0.1, awaiting: true, animated: false)
delayedHide.event("Deadline, same frame", open, short, at: 1.1, awaiting: false, animated: true)
delayedHide.event("Late full frame", open, full, at: 1.4, awaiting: false, animated: true)
delayedHide.metrics()

private var minimum = Timeline("Mac minimum height")
let refused = pixelSize(dims(1376, 650))
minimum.event("Full", open, full, at: 0, awaiting: false, animated: false)
minimum.event("Show", docked, full, at: 0.1, awaiting: true, animated: false, settledFrame: refused)
let minimumRect = minimum.event("Taller frame", docked, refused, at: 0.47, awaiting: false, animated: true, settledFrame: refused)
checkTaps(minimum, pane: docked, rect: minimumRect, host: dims(1376, 650))
minimum.metrics()

private var fixedWindow = Timeline("Unanswered refit and later toggles")
fixedWindow.event("Fixed window", open, refused, at: 0, awaiting: false, animated: false, settledFrame: refused)
fixedWindow.event("First show", docked, refused, at: 0.1, awaiting: true, animated: true, settledFrame: refused)
fixedWindow.event("Deadline, same frame", docked, refused, at: 1.1, awaiting: false, animated: true, settledFrame: refused)
fixedWindow.event("Hide without another wait", open, refused, at: 1.4, awaiting: false, animated: true, settledFrame: refused)
fixedWindow.event("Show without another wait", docked, refused, at: 1.8, awaiting: false, animated: true, settledFrame: refused)
fixedWindow.event("Changed frame", docked, short, at: 2.1, awaiting: false, animated: false)
fixedWindow.event("Hide waits again", open, short, at: 2.5, awaiting: true, animated: false)
fixedWindow.event("Full frame", open, full, at: 2.9, awaiting: false, animated: false)
fixedWindow.metrics()

var narrow = StreamFit.Transition()
let tall = dims(500, 900)
narrow.update(pane: open, frame: tall, now: 0)
narrow.update(pane: docked, frame: tall, now: 0.1)
let narrowRect = narrow.rect(frame: tall)
check(near(narrowRect.midX, landscape.width / 2) && near(narrowRect.height, landscape.height),
      "a tall capture is fitted at full-pane scale and horizontally centred while awaiting")

var transition = StreamFit.Transition()
transition.update(pane: open, frame: full, now: 0)
transition.update(pane: docked, frame: full, now: 0.1)
transition.update(pane: docked, frame: .zero, now: 0.4)
check(!transition.acceptsNewPointer && transition.deadline == 1.1, "zero size is not a new frame")
transition.update(pane: open, frame: dims(full.width, full.height + 1), now: 0.5)
check(transition.acceptsNewPointer, "pixel rounding on a rapid reversal")
transition.update(pane: docked, frame: full, now: 0.6)
transition.update(pane: docked, frame: dims(full.width - 2, full.height), now: 0.7)
check(transition.acceptsNewPointer, "a changed capture size acknowledges the refit")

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

print("\nkeyboard-transition: \(checks - failures)/\(checks) checks passed")
if failures != 0 { exit(1) }
