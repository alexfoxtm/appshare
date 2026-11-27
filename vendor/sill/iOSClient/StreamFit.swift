import CoreGraphics

/// Where the streamed Mac window goes on the device and how a touch maps back onto it, as one set of rules
/// (TB-21, docs/steps/2026-11-26-t3-ipad-keyboard-fit.md): the software keyboard's bite out of the scoped
/// viewer's pane, the area the Mac window is fitted to (the viewport sent with `fitSharedWindow`), the
/// rect the picture is drawn in (what AVSampleBufferDisplayLayer's `resizeAspect` does) and a point's
/// fraction of the frame. HEVCDisplayView draws and places the pointer sprite with `videoRect`, the input
/// view maps every touch with `fraction`, and StreamScreen measures the pane with `keyboardInset` and
/// sends `fitSize`, so drawing, mapping and the Mac's fit cannot disagree. Pure: CoreGraphics only, checked
/// by Tests/checks/keyboard-fit and keyboard-transition.
enum StreamFit {
    /// The bar of terminal keys (ScopedTerminalKeyBar) that sits on the keyboard while iTerm2 takes keys.
    static let terminalKeyBar: CGFloat = 46
    /// The shortest Mac window asked for above a keyboard: a pane shorter than this (a phone on its side)
    /// still gets a window this tall, drawn whole and smaller.
    static let minimumFitHeight: CGFloat = 200
    /// How far a keyboard's edge may miss the pane's and still count as spanning it (rounding).
    static let edgeSlop: CGFloat = 1

    /// The keyboard is docked under this pane: as wide as the pane and reaching its bottom edge. A
    /// floating keyboard is narrower and a split or undocked one stops short of the bottom: neither
    /// takes height from the picture (it floats over it, as iOS draws it). A hardware keyboard's
    /// shortcut bar is docked, so it counts.
    static func isDocked(_ keyboard: CGRect, under pane: CGRect) -> Bool {
        keyboard.minX <= pane.minX + edgeSlop && keyboard.maxX >= pane.maxX - edgeSlop
            && keyboard.maxY >= pane.maxY - edgeSlop
    }

    /// How much of the pane's bottom the keyboard covers, in the pane's points: 0 with no keyboard, one
    /// that belongs to something else (`streamKeyboard` false: Settings, a sheet, the window picker), or
    /// one not docked; else the overlap, plus the terminal key bar when it shows, never the whole pane.
    /// `pane` and `keyboard` are in one coordinate space (the window's).
    static func keyboardInset(pane: CGRect, keyboard: CGRect?, streamKeyboard: Bool, terminalBar: Bool) -> CGFloat {
        guard streamKeyboard, let keyboard, !keyboard.isNull, keyboard.height > 0, pane.height > 0,
              isDocked(keyboard, under: pane) else { return 0 }
        let bar = terminalBar ? terminalKeyBar : 0
        return max(0, min(pane.height - 1, pane.maxY - keyboard.minY + bar))
    }

    /// The pane left above the keyboard: where the settled picture is drawn.
    static func visible(pane: CGSize, inset: CGFloat) -> CGSize {
        CGSize(width: pane.width, height: max(0, pane.height - max(0, inset)))
    }

    /// The area the Mac window is fitted to, in whole points: the visible pane, so the window takes its
    /// shape and its picture fills the pane edge to edge, whole. Above a keyboard no shorter than
    /// `minimumFitHeight` (or the pane, if that is shorter).
    static func fitSize(pane: CGSize, inset: CGFloat) -> CGSize {
        let shown = visible(pane: pane, inset: inset)
        let height = inset > 0 ? max(min(minimumFitHeight, pane.height), shown.height) : shown.height
        return CGSize(width: shown.width.rounded(.down), height: height.rounded(.down))
    }

    struct Pane: Equatable {
        let size: CGSize
        let inset: CGFloat

        var visibleBounds: CGRect { CGRect(origin: .zero, size: StreamFit.visible(pane: size, inset: inset)) }
        // The zoom and its inverse use the visible pane even when the frame draws past it.
        var zoomSize: CGSize { visibleBounds.size }
        var requestedFit: CGSize { StreamFit.fitSize(pane: size, inset: inset) }
    }

    /// The old capture spans the full pane while the Mac fits its window to a docked keyboard change.
    /// The deadline belongs to the geometry change, so repeated old frames cannot extend it.
    struct Transition {
        static let timeout: Double = 1
        private(set) var pane: Pane?
        private(set) var deadline: Double?
        private var frameAtChange: CGSize?
        private var unanswered: CGSize?

        var acceptsNewPointer: Bool { deadline == nil }

        /// True when a rect change should follow the keyboard timing, including the first late frame
        /// after a timeout. A zero size (no picture) never acknowledges a resize.
        @discardableResult
        mutating func update(pane: Pane, frame: CGSize, now: Double) -> Bool {
            if frame != unanswered { unanswered = nil }
            if self.pane != pane {
                let previous = self.pane
                self.pane = pane
                deadline = nil
                frameAtChange = nil
                guard let previous, previous.inset > 0 || pane.inset > 0 else { return false }
                if frame.width > 0, frame.height > 0, !Self.matchesFit(frame, pane.requestedFit) && frame != unanswered {
                    frameAtChange = frame
                    deadline = now + Self.timeout
                }
                return true
            }
            let wasAwaiting = deadline != nil
            let newFrame = frameAtChange.map { frame.width > 0 && frame.height > 0 && frame != $0 } ?? false
            if newFrame { frameAtChange = nil }
            if newFrame || deadline.map({ now >= $0 }) == true {
                // A window that keeps the same size should keep accepting clicks on later toggles.
                if !newFrame { unanswered = frameAtChange }
                self.deadline = nil
            }
            return wasAwaiting || newFrame
        }

        func rect(frame: CGSize) -> CGRect {
            guard let pane else { return .zero }
            if deadline != nil {
                let full = StreamFit.videoRect(in: CGRect(origin: .zero, size: pane.size), videoSize: frame)
                return CGRect(x: full.minX, y: 0, width: full.width, height: full.height)
            }
            return StreamFit.videoRect(in: pane.visibleBounds, videoSize: frame)
        }

        /// The frames are in pixels, the request is in points. The encoder rounds both dimensions
        /// the same way to even pixels, so either axis can account for a difference of up to two.
        private static func matchesFit(_ frame: CGSize, _ fit: CGSize) -> Bool {
            guard fit.width > 0, fit.height > 0 else { return false }
            let ratio = fit.height / fit.width
            return abs(frame.height - frame.width * ratio) <= 2 * max(1, ratio)
        }
    }

    /// When the frame changes shape, animate its new aspect ratio from the old displayed width and
    /// top centre. Height can change with the new frame without stretching or moving its top edge.
    static func animationStart(from previous: CGRect, to next: CGRect) -> CGRect {
        CGRect(x: previous.minX, y: previous.minY, width: previous.width,
               height: previous.width * next.height / next.width)
    }

    /// Where `resizeAspect` draws a `videoSize` frame inside `bounds`: the whole frame, as large as fits,
    /// centred. `.zero` while the video size is unknown, so callers can tell "no video" from "top left".
    static func videoRect(in bounds: CGRect, videoSize: CGSize) -> CGRect {
        guard videoSize.width > 0, videoSize.height > 0, bounds.width > 0, bounds.height > 0 else { return .zero }
        let scale = min(bounds.width / videoSize.width, bounds.height / videoSize.height)
        let size = CGSize(width: videoSize.width * scale, height: videoSize.height * scale)
        return CGRect(x: bounds.minX + (bounds.width - size.width) / 2,
                      y: bounds.minY + (bounds.height - size.height) / 2,
                      width: size.width, height: size.height)
    }

    /// A point of the picture at 1× (after StreamZoom.unzoomedPoint) as a fraction of the frame drawn in
    /// `bounds`: (0, 0) its top left, (1, 1) its bottom right. Outside the frame (the black bars) clamped
    /// to its edge when `clamped` (a drag goes on past the edge), else nil (a tap there is no click).
    /// nil with no video.
    static func fraction(of point: CGPoint, in bounds: CGRect, videoSize: CGSize, clamped: Bool) -> CGPoint? {
        fraction(of: point, inVideoRect: videoRect(in: bounds, videoSize: videoSize), clamped: clamped)
    }

    static func fraction(of point: CGPoint, inVideoRect rect: CGRect, clamped: Bool) -> CGPoint? {
        guard rect.width > 0, rect.height > 0 else { return nil }
        let x = (point.x - rect.minX) / rect.width
        let y = (point.y - rect.minY) / rect.height
        if x < 0 || x > 1 || y < 0 || y > 1 {
            guard clamped else { return nil }
            return CGPoint(x: min(max(x, 0), 1), y: min(max(y, 0), 1))
        }
        return CGPoint(x: x, y: y)
    }

    /// `fraction`'s inverse: where a fraction of the frame (the Mac's pointer) shows in `bounds`, clamped
    /// to the frame. nil with no video.
    static func point(at fraction: CGPoint, in bounds: CGRect, videoSize: CGSize) -> CGPoint? {
        let rect = videoRect(in: bounds, videoSize: videoSize)
        guard rect.width > 0, rect.height > 0 else { return nil }
        let x = min(max(fraction.x, 0), 1), y = min(max(fraction.y, 0), 1)
        return CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height)
    }
}
