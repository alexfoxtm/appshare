import CoreGraphics

/// Where the streamed Mac window goes on the device and how a touch maps back onto it, as one set of rules
/// (TB-21, docs/steps/2026-11-26-t3-ipad-keyboard-fit.md): the software keyboard's bite out of the scoped
/// viewer's pane, the area the Mac window is fitted to (the viewport sent with `fitSharedWindow`), the
/// rect the picture is drawn in and a point's fraction of the frame. A scoped picture covers the pane
/// that remains (`coverRect` via `Transition.rect`). A focused field shifts that cover, clamped to the
/// overflow, so the field sits in the band; no focus, or no keyboard, leaves the cover where it was.
/// `videoRect` is the aspect-fit rect, bars only where the aspects differ. HEVCDisplayView sizes the
/// scoped picture to `Transition.rect` and the input view
/// maps that same rect, so a point on the picture hits the window and a point in a real margin does not.
/// StreamScreen measures the pane with `keyboardInset` and sends `fitSize`. Pure: CoreGraphics only, checked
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

    /// True when a previously docked keyboard frame was recorded at a different screen size (for
    /// example during an iPad orientation change before UIKit posts the rotated keyboard report).
    /// Suppressing viewport sends while stale avoids a spurious inset-0 resize burst on rotation.
    static func isStaleRotatedDockedKeyboard(_ keyboard: CGRect?, keyboardScreen: CGSize?,
                                             currentScreen: CGSize, streamKeyboard: Bool) -> Bool {
        guard let keyboard, let keyboardScreen, streamKeyboard,
              !keyboard.isNull, keyboard.height > 0,
              keyboardScreen.width > 0, keyboardScreen.height > 0,
              currentScreen.width > 0, currentScreen.height > 0,
              abs(keyboardScreen.width - currentScreen.width) > edgeSlop
                  || abs(keyboardScreen.height - currentScreen.height) > edgeSlop
        else { return false }
        return isDocked(keyboard, under: CGRect(origin: .zero, size: keyboardScreen))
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
        /// Slow or WAN resizers can take >1 s; waiting 2.0 s avoids a narrow-then-widen bounce on
        /// slow resizable windows while still falling back and remembering genuinely fixed windows.
        static let timeout: Double = 2.0
        private(set) var pane: Pane?
        private(set) var deadline: Double?
        private var frameAtChange: CGSize?
        /// A window that timed out without changing size for a requested fit height; later toggles
        /// asking for at least that height settle immediately instead of waiting again.
        private var unanswered: (frame: CGSize, fitHeight: CGFloat)?
        /// The last settled (pane, frame) pair, so rapidly reversing back to an already-settled
        /// pane clears the wait immediately even for grid-snapped or slightly off-aspect windows.
        private var settled: (pane: Pane, frame: CGSize)?
        /// The pre-change settled top edge, preserved while awaiting a same-pane keyboard refit so
        /// Phase 1 never nudges the picture in an opposing direction before the new format arrives.
        private var waitRestTop: CGFloat = 0

        var replacementPending = false

        var acceptsNewPointer: Bool { deadline == nil && !replacementPending }

        /// True when a rect change should follow the keyboard timing, including the first late frame
        /// after a timeout. A zero size (no picture) never acknowledges a resize.
        @discardableResult
        mutating func update(pane: Pane, frame: CGSize, now: Double) -> Bool {
            if let unanswered, frame != unanswered.frame { self.unanswered = nil }
            if self.pane != pane {
                let previous = self.pane
                self.pane = pane
                deadline = nil
                frameAtChange = nil
                waitRestTop = 0
                guard let previous, previous.inset > 0 || pane.inset > 0 else {
                    recordSettledIfReady(pane: pane, frame: frame)
                    return false
                }
                let alreadySettled = settled.map { $0.pane == pane && $0.frame == frame } ?? false
                let isUnanswered = unanswered.map {
                    $0.frame == frame && pane.requestedFit.height >= $0.fitHeight
                } ?? false
                if frame.width > 0, frame.height > 0,
                   !alreadySettled, !Self.matchesFit(frame, pane.requestedFit), !isUnanswered {
                    frameAtChange = frame
                    deadline = now + Self.timeout
                    waitRestTop = previous.size == pane.size
                        ? StreamFit.videoRect(in: previous.visibleBounds, videoSize: frame).minY : 0
                } else {
                    recordSettledIfReady(pane: pane, frame: frame)
                }
                return true
            }
            let wasAwaiting = deadline != nil
            let newFrame = frameAtChange.map { frame.width > 0 && frame.height > 0 && frame != $0 } ?? false
            if newFrame { frameAtChange = nil }
            if newFrame || (!replacementPending && deadline.map({ now >= $0 }) == true) {
                // A window that keeps the same size should keep accepting clicks on later toggles.
                if !newFrame, let unchanged = frameAtChange {
                    let minHeight = min(unanswered?.fitHeight ?? .infinity, pane.requestedFit.height)
                    unanswered = (unchanged, minHeight)
                }
                self.deadline = nil
                self.waitRestTop = 0
            }
            recordSettledIfReady(pane: pane, frame: frame)
            return wasAwaiting || newFrame
        }

        private mutating func recordSettledIfReady(pane: Pane, frame: CGSize) {
            if deadline == nil, !replacementPending, frame.width > 0, frame.height > 0 {
                settled = (pane, frame)
            }
        }

        func rect(frame: CGSize, zoom: StreamZoom = StreamZoom(), focus: CGRect? = nil) -> CGRect {
            guard let pane else { return .zero }
            // The picture fills the area that remains (the pane above a docked keyboard) at 1×,
            // including while a host frame is still outstanding. A pinch keeps the older
            // full-pane tracking so the zoom does not jump mid-gesture.
            let zoomed = !zoom.atRest
            // A shared window pinched out below its cover (StreamZoom.windowFitScale) is that cover shrunk
            // about the pane's middle, during a keyboard wait too, so its aspect fit stays whole and centred.
            let magnified = zoom.scale > 1 || zoom.offset != .zero
            if deadline == nil || !magnified {
                let covered = StreamFit.coverRect(in: pane.visibleBounds, videoSize: frame)
                // Zoom pans the unshifted cover (StreamZoom takes this shift into its offset as it
                // starts, `rest`), and a picture a pinch left on that cover at 1× stays on it
                // (StreamZoom.atRest). No focus, or no keyboard, is that cover exactly, so hiding the
                // keyboard restores the open rect.
                guard !zoomed else { return covered }
                let rest = StreamFit.focusRest(pane: pane, frame: frame, focus: focus)
                return covered.offsetBy(dx: rest.width, dy: rest.height)
            }
            let full = StreamFit.videoRect(in: CGRect(origin: .zero, size: pane.size), videoSize: frame)
            // Clamp in screen points first. At the coverage threshold both limits meet cleanly,
            // so pinching across it stays continuous while 1x keeps its pre-change top edge.
            var current = zoom
            current.resized(to: pane.zoomSize)
            let offset = current.zoomedPoint(.zero, in: pane.zoomSize).y
            let minimum = min(0, pane.zoomSize.height - full.height * current.scale)
            let restTop = min(waitRestTop, max(0, pane.size.height - full.height))
            let shownTop = min(restTop, max(minimum, offset + restTop))
            let top = (shownTop - offset) / current.scale
            return CGRect(x: full.minX, y: top, width: full.width, height: full.height)
        }

        /// The frames are in pixels, the request is in points. The encoder rounds both dimensions
        /// the same way to even pixels, so either axis can account for a difference of up to two.
        private static func matchesFit(_ frame: CGSize, _ fit: CGSize) -> Bool {
            guard fit.width > 0, fit.height > 0 else { return false }
            let ratio = fit.height / fit.width
            return abs(frame.height - frame.width * ratio) <= 2 * max(1, ratio)
        }
    }

    /// The first pose of a refit is the current presentation, including its height. The format
    /// may change under it. Both axes then animate to the new aspect without a step at hand-off.
    static func animationStart(from previous: CGRect, to next: CGRect, animate: Bool) -> CGRect {
        guard animate, !previous.isEmpty, !next.isEmpty else { return next }
        return previous
    }

    /// Computes the starting rectangle for a pinch-zoom continuation while a refit animation is in
    /// flight, preserving both origin offset and in-flight aspect/size interpolation monotonically
    /// so pinching during a format replacement never snaps width or height.
    static func continuedAnimationRect(target rect: CGRect,
                                       animationTargetSize: CGSize,
                                       originDelta: CGPoint,
                                       startSizeRatio: CGSize,
                                       progress u: CGFloat) -> CGRect {
        guard animationTargetSize.width > 0, animationTargetSize.height > 0, !rect.isEmpty else { return rect }
        let clamped = min(1, max(0, u))
        let remaining = (1 - clamped) * (1 - clamped)
        let sx = rect.width / animationTargetSize.width
        let sy = rect.height / animationTargetSize.height
        let widthScale = 1 + (startSizeRatio.width - 1) * remaining
        let heightScale = 1 + (startSizeRatio.height - 1) * remaining
        return CGRect(
            x: rect.minX + originDelta.x * sx * remaining,
            y: rect.minY + originDelta.y * sy * remaining,
            width: rect.width * widthScale,
            height: rect.height * heightScale
        )
    }

    /// Serializes replacement-format sample buffering with main-thread layout acknowledgments,
    /// tying every pending batch and main callback to an exact `(grant, format)` generation and
    /// bounding retained samples so a stalled main thread triggers keyframe recovery instead of
    /// unbounded memory growth. Used exclusively on the display view's single render queue.
    struct SampleGate<Sample> {
        struct Generation: Equatable {
            var grant: UInt64 = 0
            var format: UInt64 = 0
        }

        private struct Entry {
            let sample: Sample
            let bytes: Int
        }

        enum DeferResult: Equatable {
            /// Replacement keyframe accepted into the pending batch for `Generation`.
            case buffered(Generation)
            /// Replacement keyframe itself exceeded `maxPendingBytes`; batch dropped and format advanced.
            case overflow(Generation)
        }

        enum EnqueueAction: Equatable {
            /// Enqueue directly on the layer right now (no replacement batch pending).
            case enqueueNow
            /// Buffered behind the pending replacement keyframe; wait for layout ack.
            case buffered
            /// Pending buffer exceeded frame or byte budget; drop batch, flush, request keyframe.
            case overflow
        }

        static var maxPendingSamples: Int { 16 }
        static var maxPendingBytes: Int { 8 * 1024 * 1024 }

        private(set) var generation = Generation()
        private var pending: (generation: Generation, entries: [Entry], totalBytes: Int)?

        var hasPendingBatch: Bool { pending != nil }
        var pendingCount: Int { pending?.entries.count ?? 0 }
        var pendingBytes: Int { pending?.totalBytes ?? 0 }

        /// New grant or session clear: invalidates all earlier grants, formats, and pending samples.
        @discardableResult
        mutating func beginNewGrant() -> Generation {
            generation.grant &+= 1
            generation.format &+= 1
            pending = nil
            return generation
        }

        /// New format description, blank, or interruption flush: invalidates earlier format batches.
        @discardableResult
        mutating func beginNewFormat() -> Generation {
            generation.format &+= 1
            pending = nil
            return generation
        }

        /// Hold the replacement keyframe until main commits the matching layout for `generation`.
        /// Enforces `maxPendingBytes` on the first sample too so oversized wire frames cannot bypass the cap.
        mutating func deferReplacement(_ sample: Sample, bytes: Int) -> DeferResult {
            let clamped = max(0, bytes)
            if clamped > Self.maxPendingBytes {
                pending = nil
                generation.format &+= 1
                return .overflow(generation)
            }
            pending = (generation, [Entry(sample: sample, bytes: clamped)], clamped)
            return .buffered(generation)
        }

        /// Route a subsequent sample (e.g. delta) while preserving strict FIFO order.
        mutating func accept(_ sample: Sample, bytes: Int) -> EnqueueAction {
            guard var batch = pending else { return .enqueueNow }
            let size = max(0, bytes)
            if batch.entries.count >= Self.maxPendingSamples || batch.totalBytes + size > Self.maxPendingBytes {
                pending = nil
                generation.format &+= 1
                return .overflow
            }
            batch.entries.append(Entry(sample: sample, bytes: size))
            batch.totalBytes += size
            pending = batch
            return .buffered
        }

        /// Main acknowledged layout for `acknowledged`; drain only if it matches the live generation.
        mutating func drain(for acknowledged: Generation) -> [Sample]? {
            guard let batch = pending, batch.generation == acknowledged, generation == acknowledged else {
                return nil
            }
            pending = nil
            return batch.entries.map(\.sample)
        }
    }

    /// Where `resizeAspect` draws a `videoSize` frame inside `bounds`: the whole frame, as large as fits,
    /// centred. `.zero` while the video size is unknown, so callers can tell "no video" from "top left".
    static func videoRect(in bounds: CGRect, videoSize: CGSize) -> CGRect {
        placed(in: bounds, videoSize: videoSize, cover: false)
    }

    /// The same aspect, grown until it covers `bounds`. The pane clips the overflow. A point outside
    /// this rect is a real margin and is not a click. `.zero` while the video size is unknown.
    static func coverRect(in bounds: CGRect, videoSize: CGSize) -> CGRect {
        placed(in: bounds, videoSize: videoSize, cover: true)
    }

    /// How far the focused field moves the covered picture at rest in `pane` (`focusShifted`): zero with no
    /// docked keyboard, no field or no frame. StreamZoom's `rest`, so a pinch starts where the picture shows.
    static func focusRest(pane: Pane, frame: CGSize, focus: CGRect?) -> CGSize {
        guard pane.inset > 0 else { return .zero }
        let covered = coverRect(in: pane.visibleBounds, videoSize: frame)
        guard !covered.isEmpty else { return .zero }
        let shifted = focusShifted(covered, in: pane.visibleBounds, focus: focus)
        return CGSize(width: shifted.minX - covered.minX, height: shifted.minY - covered.minY)
    }

    /// Slides a covered picture so `focus` (a unit rectangle of the frame) sits in `visible`.
    /// The shift on an axis is the field's middle minus the band's middle, clamped to that axis's
    /// overflow, then applied back toward the band: a field below the middle moves the picture up.
    /// X moves only when the picture overflows the band sideways. No focus leaves `rect` untouched.
    static func focusShifted(_ rect: CGRect, in visible: CGRect, focus: CGRect?) -> CGRect {
        guard let focus, focus.width > 0, focus.height > 0, rect.width > 0, rect.height > 0,
              visible.width > 0, visible.height > 0 else { return rect }
        let field = CGRect(x: rect.minX + focus.minX * rect.width,
                           y: rect.minY + focus.minY * rect.height,
                           width: focus.width * rect.width,
                           height: focus.height * rect.height)
        var shifted = rect
        let dy = clampShift(field.midY - visible.midY, visible.minY - rect.minY, visible.maxY - rect.maxY)
        shifted.origin.y -= dy
        if rect.minX < visible.minX - 0.001 || rect.maxX > visible.maxX + 0.001 {
            let dx = clampShift(field.midX - visible.midX, visible.minX - rect.minX, visible.maxX - rect.maxX)
            shifted.origin.x -= dx
        }
        return shifted
    }

    private static func clampShift(_ value: CGFloat, _ boundA: CGFloat, _ boundB: CGFloat) -> CGFloat {
        let lower = min(boundA, boundB)
        let upper = max(boundA, boundB)
        return min(max(value, lower), upper)
    }

    private static func placed(in bounds: CGRect, videoSize: CGSize, cover: Bool) -> CGRect {
        guard videoSize.width > 0, videoSize.height > 0, bounds.width > 0, bounds.height > 0 else { return .zero }
        let fit = min(bounds.width / videoSize.width, bounds.height / videoSize.height)
        let fill = max(bounds.width / videoSize.width, bounds.height / videoSize.height)
        let scale = cover ? fill : fit
        let size = CGSize(width: videoSize.width * scale, height: videoSize.height * scale)
        return CGRect(x: bounds.midX - size.width / 2,
                      y: bounds.midY - size.height / 2,
                      width: size.width, height: size.height)
    }

    /// A point of the picture at 1× (after StreamZoom.unzoomedPoint) as a fraction of the frame drawn in
    /// `bounds`: (0, 0) its top left, just inside (1, 1) its bottom right (`inside`). Outside the frame (the
    /// black bars) clamped to its edge when `clamped` (a drag goes on past the edge), else nil (a tap there is
    /// no click). nil with no video.
    static func fraction(of point: CGPoint, in bounds: CGRect, videoSize: CGSize, clamped: Bool) -> CGPoint? {
        fraction(of: point, inVideoRect: videoRect(in: bounds, videoSize: videoSize), clamped: clamped)
    }

    static func fraction(of point: CGPoint, inVideoRect rect: CGRect, clamped: Bool) -> CGPoint? {
        guard rect.width > 0, rect.height > 0 else { return nil }
        let x = (point.x - rect.minX) / rect.width
        let y = (point.y - rect.minY) / rect.height
        if x < 0 || x > 1 || y < 0 || y > 1 {
            guard clamped else { return nil }
            return inside(CGPoint(x: min(max(x, 0), 1), y: min(max(y, 0), 1)))
        }
        return inside(CGPoint(x: x, y: y))
    }

    /// The largest fraction a position goes out with. A shared window takes positions in the half-open square
    /// [0, 1) and drops 1 itself, so the frame's right and bottom edges (a touch on the picture's last point, a
    /// trackpad cursor parked there) go out just inside them: still on the last pixel of any frame narrower
    /// than a million pixels. The same value as the Galaxy's ScopedPointer.
    static let lastInside: CGFloat = 1 - 1e-6

    /// A fraction already within [0, 1] with its right and bottom edges moved to `lastInside`.
    static func inside(_ fraction: CGPoint) -> CGPoint {
        CGPoint(x: min(fraction.x, lastInside), y: min(fraction.y, lastInside))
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
