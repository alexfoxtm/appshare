import CoreGraphics
import Foundation

/// Pinch to zoom on the stream picture (issue #65; Noah's decisions of 2026-10-19 and 2026-10-20): two
/// fingers on the picture zoom it from 1× to 5×, centred on the pinch (the midpoint between the
/// fingers) as a photo in Photos is, and move it with that midpoint; no slider, and the Mac's pointer
/// does not affect the pinch. An optional trackpad setting pans a zoomed picture near its edges.
/// A slight pinch out leaves the
/// picture where it is; only a pinch all the way out gives back the whole picture. The zoom is this
/// device's alone: nothing is sent, and the Mac's window and the viewport stay as they are.
///
/// The picture is drawn scaled about the pane's middle, then moved by `offset` (`ZoomedStreamView`:
/// `.scaleEffect(scale).offset(offset)` on the stream's view), so a point `u` of the pane as it is at
/// 1× shows at `c + scale·(u − c) + offset`, `c` the pane's middle. The offset is kept against the picture,
/// not the pane (`picture`, the stream's shape, fitted in the pane at 1×): on an axis where the zoomed
/// picture is larger than the pane it covers the pane, so a pan never brings a bar in, and on an axis where
/// it is smaller it stays centred. With no picture known the pane is the picture, as before. Full Screen
/// Mirror's Fill (`framing`; owner, 2026-12-05 and 2026-12-06) starts at the scale where the picture covers
/// the pane, cropped at two edges, and a pinch zooms in from there to five times that. The input view
/// takes every touch back through `unzoomedPoint` before it makes it a fraction of the frame, and a
/// scroll's movement through `unzoomedDelta`, so a tap, a click, the Pencil, a hover and a scroll land
/// on the pixel shown under the finger, and the content under a scrolling finger moves with it.
///
/// A shared window (`window`) is drawn at 1× to cover its pane (StreamFit.coverRect via Transition.rect),
/// cropped where its shape and the pane's differ. Its floor is below 1×: `windowFitScale`, where the whole
/// window is aspect-fitted in the pane with bars only where the shapes differ (StreamFit.videoRect), so a
/// pinch out and Fit (`fitWindow`) show all of it. It still starts at 1×, and zooms in to five times that.
///
/// Who a stroke on the picture belongs to, the Mac or the picture, is `Stroke`'s.
/// Pure: CoreGraphics and Foundation (Tests/checks/stream-zoom).
struct StreamZoom: Equatable, Sendable {
    static let minScale: CGFloat = 1
    static let maxScale: CGFloat = 5

    /// Fit shows the whole picture with bars where its shape and the pane's differ; Fill covers the pane.
    enum Framing: String, Equatable, Sendable {
        case fit, fill

        /// Where each viewer keeps the last choice (UserDefaults).
        static let key = "AppShare.mirrorFraming"
        /// Full Screen Mirror starts in Fill.
        static let standard = Framing.fill

        var toggled: Framing { self == .fill ? .fit : .fill }

        static func saved(_ raw: String?) -> Framing { raw.flatMap(Framing.init(rawValue:)) ?? standard }
    }
    /// A stroke that leaves the picture under this is the whole picture again (`settle`): the 1 % or so
    /// between them shows nothing more, and two fingers on a picture that looks whole would otherwise
    /// move it rather than scroll the Mac (`Stroke`).
    static let wholeBelow: CGFloat = 1.02

    /// `floor` to five times `base`: 1 to 5 in Fit; a shared window's aspect fit to 5.
    private(set) var scale: CGFloat = 1
    /// How far the scaled picture is moved, in the pane's points; zero at 1×.
    private(set) var offset: CGSize = .zero
    /// The pane the offset was made in: the last pinch's, or the last `resized(to:)`.
    private(set) var pane: CGSize = .zero
    /// Fit everywhere but Full Screen Mirror, which sets it from the viewer's choice.
    private(set) var framing: Framing = .fit
    /// The stream's size (any size of its shape). Zero: not known, and the pane stands for it.
    private(set) var picture: CGSize = .zero
    /// A shared window's frame (any size of its shape), drawn at 1× to cover the pane. Zero: not a shared
    /// window, or its frame not known yet, and the floor is the framing's.
    private(set) var window: CGSize = .zero
    /// Where the renderer moves a shared window at rest (1×, no offset of its own): the docked keyboard's
    /// focus shift (StreamFit.focusRest). Once the zoom moves the picture the renderer drops that shift and
    /// draws the unshifted cover through this zoom, so the first pinch step takes the shift into `offset`
    /// first: the pixel under the fingers is measured where it shows, and stays there. The shift applies only
    /// `atRest`.
    private(set) var rest: CGSize = .zero
    /// A pinch put the picture where it is, and nothing but a pinch has moved it since: it stays there, and
    /// the renderer's shift (`rest`) does not apply, at 1× with no offset too (a shared window's centred
    /// cover, panned to over a focused field).
    private(set) var held = false
    /// The user chose Fit. It keeps the whole window through a pane change even when the old floor is 1×
    /// (the window's shape is the pane's), where a floor alone cannot tell Fit from the ordinary cover. A
    /// pinch or `reset` ends it.
    private(set) var fitChosen = false

    /// A scale this near 1× is 1× at a lift: the roundoff of a stroke's steps (spacings of 100, 80, 82 and
    /// 100 multiply back to 0.9999999999999999), not a zoom anyone made.
    static let roundoff: CGFloat = 1e-9

    var isZoomed: Bool { scale > Self.minScale }
    /// Following the field: 1×, no offset, and not held. The renderer draws the cover moved by `rest`.
    var atRest: Bool { !held && scale == Self.minScale && offset == .zero }
    /// Drawn other than at 1× in place: zoomed in, moved, or a shared window pinched out below its cover.
    var transformed: Bool { scale != Self.minScale || offset != .zero }
    /// The scale the picture is drawn at: below 1× only for a shared window (`floor`).
    var shownScale: CGFloat { scale > 0 && scale.isFinite ? scale : Self.minScale }

    /// The picture at 1× in a pane of `size`: fitted, as the stream's view draws it.
    /// A shared window at 1× is its cover (StreamFit.coverRect), larger than the pane on one axis: the pan
    /// keeps the point under the fingers there, and centres the axis once the window fits it.
    func content(in size: CGSize) -> CGSize {
        if window.width > 0, window.height > 0, size.width > 0, size.height > 0 {
            let cover = max(size.width / window.width, size.height / window.height)
            return CGSize(width: window.width * cover, height: window.height * cover)
        }
        guard picture.width > 0, picture.height > 0, size.width > 0, size.height > 0 else { return size }
        let fit = min(size.width / picture.width, size.height / picture.height)
        return CGSize(width: picture.width * fit, height: picture.height * fit)
    }

    /// The scale where a picture of this shape first covers a pane of `size`: 1 when either is unknown.
    static func coverScale(picture: CGSize, pane size: CGSize) -> CGFloat {
        guard picture.width > 0, picture.height > 0, size.width > 0, size.height > 0 else { return minScale }
        let fit = min(size.width / picture.width, size.height / picture.height)
        return max(minScale, max(size.width / (picture.width * fit), size.height / (picture.height * fit)))
    }

    /// The scale, against a shared window's cover of a pane of `size` at 1×, where the whole window first
    /// fits that pane: its aspect fit, bars only where the shapes differ. 1 when either is unknown or the
    /// shapes match; below 1 otherwise.
    static func windowFitScale(window: CGSize, pane size: CGSize) -> CGFloat {
        guard window.width > 0, window.height > 0, size.width > 0, size.height > 0 else { return minScale }
        let across = size.width / window.width, down = size.height / window.height
        return min(minScale, min(across, down) / max(across, down))
    }

    /// The least scale in a pane of `size`: 1 in Fit, the cover scale in Fill, and a shared window's
    /// aspect fit (`windowFitScale`).
    func floor(in size: CGSize) -> CGFloat {
        if window.width > 0, window.height > 0 { return Self.windowFitScale(window: window, pane: size) }
        return framing == .fill ? Self.coverScale(picture: picture, pane: size) : Self.minScale
    }

    /// Where the picture starts and what a zoom is kept in proportion to: the floor, or 1× (a shared
    /// window's cover) when the floor is below it.
    func base(in size: CGSize) -> CGFloat { max(Self.minScale, floor(in: size)) }

    /// The greatest: five times the base.
    func ceiling(in size: CGSize) -> CGFloat { base(in: size) * Self.maxScale }

    /// How far a shared window may run past an edge of its pane and still count as whole: a point, the
    /// rounding between a window the Mac fitted to the pane (whole points, even pixels) and the pane. Apart
    /// from `wholeBelow`, which settles a stroke.
    static let cropTolerance: CGFloat = 1

    /// A shared window shows less than all of itself: as drawn now, panned and shifted, one of its four
    /// edges runs past the pane's by more than `cropTolerance`.
    var cropsWindow: Bool {
        guard let r = windowRect(in: pane) else { return false }
        let t = Self.cropTolerance
        return r.minX < -t || r.minY < -t || r.maxX > pane.width + t || r.maxY > pane.height + t
    }

    /// Where a shared window is drawn in a pane of `size`, in its points: its cover, centred, moved by `rest`
    /// at rest and through the zoom otherwise (`drawTransform`), as HEVCDisplayView draws it. nil with no window.
    func windowRect(in size: CGSize) -> CGRect? {
        guard window.width > 0, window.height > 0, size.width > 0, size.height > 0 else { return nil }
        let c = content(in: size)
        let cover = CGRect(x: (size.width - c.width) / 2, y: (size.height - c.height) / 2, width: c.width, height: c.height)
        guard !atRest else { return cover.offsetBy(dx: rest.width, dy: rest.height) }
        return cover.applying(drawTransform(in: size))
    }

    /// The zoom as the renderer applies it to the picture at 1× in a pane of `size`: scaled by `scale` and
    /// moved so a point `u` lands on `zoomedPoint(u)`. Identity at rest.
    func drawTransform(in size: CGSize) -> CGAffineTransform {
        let s = shownScale
        let origin = zoomedPoint(.zero, in: size)
        return CGAffineTransform(a: s, b: 0, c: 0, d: s, tx: origin.x, ty: origin.y)
    }

    /// The renderer's shift of a shared window at rest (StreamFit.focusRest): zero with no keyboard or field.
    mutating func setRest(_ shift: CGSize) {
        rest = shift.width.isFinite && shift.height.isFinite ? shift : .zero
    }

    /// At a shared window's floor: all of it shows.
    private func atWindowFloor(in size: CGSize) -> Bool {
        window.width > 0 && window.height > 0 && scale <= floor(in: size) + 0.001
    }

    /// How far the picture may move at `scale` in a pane of `size` and still never show a bar on an axis it
    /// covers (centred on an axis it does not).
    func limits(scale: CGFloat, in size: CGSize) -> CGSize {
        let shown = content(in: size)
        return CGSize(width: max(0, (shown.width * scale - size.width) / 2),
                      height: max(0, (shown.height * scale - size.height) / 2))
    }

    /// The whole picture in this framing: Fit's whole picture, or Fill's covering one, centred. A shared
    /// window's cover (1×).
    mutating func reset() {
        scale = base(in: pane)
        offset = .zero
        held = false
        fitChosen = false
    }

    /// Fit (the shared window's Fit button): the floor, centred. All of a shared window, aspect-fitted.
    mutating func fitWindow() {
        scale = floor(in: pane)
        offset = .zero
        fitChosen = true
    }

    /// A shared window's frame size (zero: none). A window fitted stays fitted; another zoom is kept to the
    /// new floor and ceiling.
    mutating func setWindow(_ size: CGSize) {
        let next = size.width > 0 && size.height > 0 ? size : .zero
        let was = self
        guard next != window else { return }
        let fitted = window.width > 0 && (fitChosen || (atWindowFloor(in: pane) && floor(in: pane) < Self.minScale))
        window = next
        settleInside(scale: fitted ? floor(in: pane) : scale, in: pane)
        releaseIfMoved(from: was)
    }

    /// Another pane or window moved the picture: it is no longer where a pinch put it.
    private mutating func releaseIfMoved(from was: StreamZoom) {
        if scale != was.scale || offset != was.offset { held = false }
    }

    /// Fill or Fit (the Mirror toolbar's toggle): the picture starts whole in the new framing.
    mutating func setFraming(_ next: Framing) {
        framing = next
        reset()
    }

    /// The stream's shape changed (another display, the first frame): the zoom over the floor stays.
    mutating func setPicture(_ size: CGSize) {
        let next = size.width > 0 && size.height > 0 ? size : .zero
        guard next != picture else { return }
        let ratio = scale / base(in: pane)
        picture = next
        settleInside(scale: ratio * base(in: pane), in: pane)
    }

    /// `scale` kept to the floor and ceiling of a pane of `size`, and the offset kept inside the picture.
    private mutating func settleInside(scale wanted: CGFloat, in size: CGSize) {
        let low = floor(in: size)
        scale = min(ceiling(in: size), max(low, wanted))
        let edge = limits(scale: scale, in: size)
        offset = CGSize(width: min(edge.width, max(-edge.width, offset.width)),
                        height: min(edge.height, max(-edge.height, offset.height)))
    }

    /// One step of a pinch in a pane of `size`: the scale times `factor` (kept to the floor and five times
    /// it: 1×–5× in Fit), and the point of the picture that was under `from` (the fingers' last midpoint)
    /// now under `to` (their midpoint now), as far as the picture's edges allow. Reaching 1× in Fit is the
    /// whole picture, centred; at Fill's floor the picture still pans inside its cropped edges.
    mutating func pinch(factor: CGFloat, from: CGPoint, to: CGPoint, in size: CGSize) {
        guard size.width > 0, size.height > 0, factor > 0, factor.isFinite else { return }
        pane = size
        // From rest the picture shows shifted (`rest`): the step starts from where it shows.
        if atRest { offset = rest }
        held = true
        fitChosen = false
        let low = floor(in: size)
        let oldScale = max(low, scale)
        var nextScale = min(ceiling(in: size), max(low, oldScale * factor))
        if nextScale <= low + 0.001 { nextScale = low }
        let cx = size.width / 2
        let cy = size.height / 2
        let ratio = nextScale / oldScale
        let rawX = (to.x - cx) - (from.x - cx - offset.width) * ratio
        let rawY = (to.y - cy) - (from.y - cy - offset.height) * ratio
        let edge = limits(scale: nextScale, in: size)
        scale = nextScale
        offset = CGSize(
            width: min(edge.width, max(-edge.width, rawX)),
            height: min(edge.height, max(-edge.height, rawY))
        )
    }

    static let followPointerKey = "AppShare.followTrackpadPointer"

    /// Keep the trackpad pointer inside a small edge margin without changing zoom.
    /// Fractions are relative to the fitted video, not the surrounding pane.
    mutating func followPointer(_ pointer: CGPoint, in picture: CGRect) {
        guard isZoomed, pane.width > 0, pane.height > 0,
              !picture.isEmpty, (0...1).contains(pointer.x), (0...1).contains(pointer.y) else { return }
        let point = CGPoint(x: picture.minX + pointer.x * picture.width,
                            y: picture.minY + pointer.y * picture.height)
        let shown = zoomedPoint(point, in: pane)
        func correction(_ position: CGFloat, extent: CGFloat) -> CGFloat {
            let margin = min(36, 0.18 * extent)
            let safe = min(extent - margin, max(margin, position))
            return safe - position
        }
        let shift = CGPoint(x: correction(shown.x, extent: pane.width),
                            y: correction(shown.y, extent: pane.height))
        if shift != .zero { pinch(factor: 1, from: .zero, to: shift, in: pane) }
    }

    /// The stroke that zoomed is over: a picture left within `wholeBelow` of the floor is at the floor
    /// (Fit's whole picture; Fill's covering one where the fingers left it).
    /// A shared window left just over its cover is at the cover, as before its floor went below it, and so is
    /// one a `roundoff` under it. At the cover where the field would put it (half a point), it is `atRest`
    /// again; anywhere else at the cover, the centre too, it stays where the stroke left it (`held`).
    mutating func settle() {
        let low = floor(in: pane)
        if scale < low * Self.wholeBelow {
            settleInside(scale: low, in: pane)
        } else if low < Self.minScale, scale >= Self.minScale - Self.roundoff, scale < Self.wholeBelow {
            settleInside(scale: Self.minScale, in: pane)
        }
        // At 1× where the field would put it: at rest again, so the shift follows the field.
        if scale == Self.minScale,
           abs(offset.width - rest.width) < 0.5, abs(offset.height - rest.height) < 0.5 {
            offset = .zero
            held = false
        }
    }

    /// The pane is another size (a turn, the other layout, Split View or Stage Manager, a fold of the
    /// iPhone Duo, Larger Picture's pane at the picture's shape): the zoom over the floor stays, and so
    /// does the point of the picture at the pane's middle (the offset in proportion, kept inside the edges).
    mutating func resized(to size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let was = self
        defer {
            pane = size
            releaseIfMoved(from: was)
        }
        guard pane.width > 0, pane.height > 0 else {
            settleInside(scale: max(scale, floor(in: size)), in: size)
            return
        }
        guard pane != size else { return }
        // A window of exactly the pane's shape is at 1× and at its floor too, but it covers the pane: a
        // shrink (the keyboard) keeps that cover and the field's shift, as a window a rounding off the
        // shape does, rather than dropping to the new aspect fit. Only a window fitted below 1× follows
        // the new floor, or one the user fitted, whose floor may be 1× here and below it on the new pane.
        let fitted = window.width > 0 && (fitChosen || (atWindowFloor(in: pane) && floor(in: pane) < Self.minScale))
        let ratio = scale / base(in: pane)
        offset = CGSize(width: offset.width * size.width / pane.width, height: offset.height * size.height / pane.height)
        settleInside(scale: fitted ? floor(in: size) : ratio * base(in: size), in: size)
    }

    /// A point of the pane on screen, back to where it is in the picture at 1×: what the input view
    /// takes as a fraction of the frame.
    func unzoomedPoint(_ point: CGPoint, in size: CGSize) -> CGPoint {
        guard transformed, size.width > 0, size.height > 0 else { return point }
        let cx = size.width / 2
        let cy = size.height / 2
        let s = shownScale
        return CGPoint(
            x: cx + (point.x - cx - offset.width) / s,
            y: cy + (point.y - cy - offset.height) / s
        )
    }

    /// Where a point of the picture at 1× shows on screen now (`unzoomedPoint`'s inverse).
    func zoomedPoint(_ point: CGPoint, in size: CGSize) -> CGPoint {
        guard transformed, size.width > 0, size.height > 0 else { return point }
        let cx = size.width / 2
        let cy = size.height / 2
        let s = shownScale
        return CGPoint(x: cx + (point.x - cx) * s + offset.width,
                       y: cy + (point.y - cy) * s + offset.height)
    }

    /// The part of the picture at 1× that shows in a pane of `size`, in its points.
    func visibleRect(in size: CGSize) -> CGRect {
        let origin = unzoomedPoint(.zero, in: size)
        let s = shownScale
        return CGRect(x: origin.x, y: origin.y, width: size.width / s, height: size.height / s)
    }

    /// A scroll's movement on screen, in the picture's points at 1×: the content under the fingers
    /// moves as far as they do (a finger's, a trackpad's and a wheel's alike, as a zoomed scroll view's
    /// on iPadOS), whatever the zoom. Reverse Scrolling turns it around afterwards.
    func unzoomedDelta(_ delta: CGPoint) -> CGPoint {
        let s = shownScale
        return CGPoint(x: delta.x / s, y: delta.y / s)
    }

    /// Follow the Pointer's pad step (Saffsanity/sill PR #327): a trackpad move, in frame fractions
    /// as `TrackpadSurface` measures it, undone by the picture's zoom while the switch is on. Frame
    /// fractions are magnified with the picture, so without this, zooming into a small target
    /// speeds the pointer up instead of making the target easier to reach. Off, the step is the
    /// finger's. Pointer motion only: the pad's two-finger scroll keeps its own `unzoomedDelta`.
    static func padStep(_ step: CGPoint, zoom: StreamZoom, on: Bool) -> CGPoint {
        on ? zoom.unzoomedDelta(step) : step
    }
}

extension StreamZoom {
    /// Who a stroke on the picture belongs to. One finger is always the Mac's (a tap, a hold, a drag's
    /// scroll), as before the zoom. Two fingers at 1× are the Mac's scroll, as before, unless they pinch
    /// first: their spacing changes more than their midpoint moves (`pinchTravel`, before the finger
    /// pan begins; when it begins, `panBegan`), and then they are the picture's. A window share uses
    /// that same rule at every scale. In other sessions two fingers on a zoomed picture always move
    /// it. Three fingers take the stroke (TrackpadGestures, `silenced`), and the
    /// picture goes back to how the stroke found it. Once decided, a stroke keeps its owner until its
    /// last finger lifts, so a scroll never turns into a zoom halfway, and a pinch's fingers never
    /// scroll the Mac when one of them lifts.
    ///
    /// Fed every direct touch on the picture, in the pane's points, by the input view's stroke observer
    /// (each touch's id as it landed; a touch event's moves together, so one event is one step); told
    /// when the finger pan begins and when three fingers take the stroke. While the picture owns the stroke, the first two fingers down drive it: the factor is
    /// their spacing now over their spacing at the last step, the midpoint theirs, and from the moment
    /// they pinch it catches up from where they landed, so the point of the picture that was under them
    /// stays under them.
    ///
    /// Under Pinch's Zoom on ‹Mac› (PinchRouting, PR #261) the same rule decides, and a pinch is the Mac's
    /// own instead of the picture's (`Target.mac`, `Owner.macPinch`): its steps are the Mac's magnify and,
    /// with Rotate on ‹Mac›, rotate gestures (`macSteps`), and nothing zooms. Then fingers that turn more
    /// than their midpoint moves are a pinch too, as fingers that spread are. One rule for both, so a stroke
    /// is the Mac's scroll or its pinch, never both. On a trackpad of Sill's own the same, at its pointer
    /// (TrackpadSurface).
    struct Stroke: Equatable, Sendable {
        enum Owner: Equatable, Sendable {
            /// No finger down.
            case none
            /// Fingers down, the stroke not decided.
            case undecided
            /// The Mac's: the finger pan scrolls it. The picture stays as it is.
            case mac
            /// The picture's: two fingers pinch and move it. Nothing goes to the Mac.
            case picture
            /// The Mac's own pinch (`Target.mac`): two fingers that pinch, or turn with Rotate on ‹Mac›, pinch
            /// and turn what is under them on the Mac (`macSteps`). Nothing zooms here, and nothing scrolls.
            case macPinch
            /// Three fingers: a gesture for the Mac (TrackpadGestures). The picture as the stroke found it.
            case gesture
        }

        /// What a stroke's pinch is for, taken as its first finger lands (PinchRouting): the picture's zoom
        /// (Zoom Picture, the default, and on every Mac that cannot take a pinch), or the Mac's own pinch,
        /// and its turn with Rotate on ‹Mac› (`turns`).
        enum Target: Equatable, Sendable {
            case picture
            case mac(turns: Bool)
            var turns: Bool { if case .mac(true) = self { return true } else { return false } }
        }

        /// One step of the Mac's pinch or turn, in order, for the caller to send at `macAt` (InputEvent.magnify,
        /// .rotate): each opens once its own measure from where the pair landed passes `pinchTravel` (the
        /// spacing's change; the turn's arc, each finger's travel about their midpoint), catching up from there,
        /// then changes by what moved since its last step, and ends when the pair breaks or the stroke does.
        enum MacStep: Equatable, Sendable {
            enum Phase: Equatable, Sendable { case began, changed, ended }
            /// `amount`: the spacing now over the spacing at the last step, less 1 (NSEvent.magnification's unit).
            case magnify(Phase, amount: Double)
            /// `degrees`: the turn since the last step, counterclockwise positive as the Mac's (the pane's y runs
            /// down, so its own angle turns the other way).
            case rotate(Phase, degrees: Double)
        }

        /// How far two fingers' spacing changes, more than their midpoint moves, before the finger pan
        /// begins, for a pinch: the picture's.
        static let pinchTravel: CGFloat = 12
        /// Two fingers closer than this tell no scale (they are one on the glass).
        static let minSpacing: CGFloat = 1

        private(set) var owner: Owner = .none
        /// What the stroke's pinch is for, from its first finger on.
        private(set) var target: Target = .picture
        /// What the last call gave the Mac's pinch and turn, in order; empty when it gave nothing. Each call
        /// starts it afresh, so the caller sends it after each.
        private(set) var macSteps: [MacStep] = []
        /// Where the Mac's pinch and turn are, in the pane's points: the pair's midpoint where it landed, as
        /// the stroke's first gesture for the Mac opened. Kept for the stroke, as a trackpad keeps its pointer.
        private(set) var macAt: CGPoint? = nil
        /// The Mac's pinch, while open: the pair's spacing at its last step. Its turn, while open: the pair's
        /// angle at its last step (radians, the pane's).
        private var magnifyLast: CGFloat? = nil
        private var rotateLast: CGFloat? = nil
        /// Every finger down, where it is now.
        private var at: [Int: CGPoint] = [:]
        /// The two fingers that drive the picture, in the order they landed.
        private var pair: [Int] = []
        /// Where they were when the second landed, and at the last step taken.
        private var pairFrom: [CGPoint] = []
        private var pairLast: [CGPoint] = []
        /// The zoom as the stroke found it, and as its last step left it.
        private var before: StreamZoom? = nil
        private var made: StreamZoom? = nil

        /// The finger pan may scroll the Mac: the stroke is the Mac's, or no finger of it was seen (as
        /// before the zoom).
        var scrollsMac: Bool { owner == .mac || owner == .none }
        /// Fingers down now.
        var fingers: Int { at.count }

        /// A finger lands at `point`. Two fingers down make the pair; an existing pinch keeps
        /// ownership even after one of its fingers lifts and another lands.
        /// `target`: what a pinch of the stroke is for, read at its first finger (PinchRouting).
        mutating func down(_ id: Int, at point: CGPoint, zoom: StreamZoom, panZoomedPicture: Bool = true,
                           target: Target = .picture) {
            macSteps = []
            if owner == .none {
                owner = .undecided
                before = zoom
                self.target = target
            }
            at[id] = point
            guard owner == .undecided || owner == .picture || owner == .macPinch, pair.count < 2, at.count == 2 else { return }
            formPair()
            if owner == .undecided, self.target == .picture, zoom.isZoomed, panZoomedPicture { owner = .picture }
        }

        /// Fingers move, one touch event's together (each id to where it is now): while the picture owns
        /// the stroke, its pair's move is one step of the pinch in a pane of `size`. True when the zoom
        /// changed.
        @discardableResult
        mutating func moved(_ moves: [Int: CGPoint], zoom: inout StreamZoom, in size: CGSize) -> Bool {
            macSteps = []
            var seen = false
            for (id, point) in moves where at[id] != nil {
                at[id] = point
                seen = true
            }
            guard seen, pair.count == 2, pair.contains(where: { moves[$0] != nil }),
                  let a = at[pair[0]], let b = at[pair[1]] else { return false }
            if owner == .undecided {
                let (spacing, travel) = Self.change(from: pairFrom, to: [a, b])
                let pinched = max(spacing, target.turns ? Self.turnTravel(from: pairFrom, to: [a, b]) : 0)
                guard pinched >= Self.pinchTravel, pinched > travel else { return false }
                owner = target == .picture ? .picture : .macPinch   // a pinch: caught up from where the pair landed (pairLast == pairFrom)
            }
            if owner == .macPinch {
                macStep(to: [a, b])
                return false
            }
            guard owner == .picture else { return false }
            let last = pairLast
            pairLast = [a, b]
            let was = Self.distance(last[0], last[1]), now = Self.distance(a, b)
            guard was >= Self.minSpacing, now >= Self.minSpacing else { return false }
            let before = zoom
            zoom.pinch(factor: now / was, from: Self.midpoint(last[0], last[1]), to: Self.midpoint(a, b), in: size)
            made = zoom
            return zoom != before
        }

        /// The finger pan began (its fingers' midpoint moved UIKit's hysteresis): the Mac's scroll, unless
        /// the stroke is already the picture's (a pinch, two fingers on a zoomed picture) or its two
        /// fingers' spacing has changed more than their midpoint moved (a pinch whose midpoint moved
        /// too). A tie is the Mac's, as before the zoom.
        mutating func panBegan() {
            macSteps = []
            guard owner == .undecided else { return }
            if pair.count == 2, let a = at[pair[0]], let b = at[pair[1]] {
                let (spacing, travel) = Self.change(from: pairFrom, to: [a, b])
                let pinched = max(spacing, target.turns ? Self.turnTravel(from: pairFrom, to: [a, b]) : 0)
                if pinched > travel {
                    owner = target == .picture ? .picture : .macPinch
                    if owner == .macPinch { macStep(to: [a, b]) }
                    return
                }
            }
            owner = .mac
        }

        /// A finger lifts, or UIKit cancels it (the system took the touch). One of a picture's pair
        /// lifting leaves the picture where it is (two fingers down again carry on); the last finger
        /// ends the stroke, and a picture left within `wholeBelow` of the whole is the whole one. True
        /// when the zoom changed.
        @discardableResult
        mutating func up(_ id: Int, zoom: inout StreamZoom) -> Bool {
            macSteps = []
            guard at.removeValue(forKey: id) != nil else { return false }
            if pair.contains(id) {
                pair = []
                pairFrom = []
                pairLast = []
                if owner == .picture, at.count == 2 { formPair() }
                // The Mac's pinch and turn end with their pair, as a trackpad's do when a finger lifts; two
                // fingers down again open them afresh from where those landed, at the stroke's place.
                if owner == .macPinch { closeMac(); if at.count == 2 { formPair() } }
            }
            guard at.isEmpty else { return false }
            let ended = owner
            self = Stroke()
            guard ended == .picture else { return false }
            let before = zoom
            zoom.settle()
            return zoom != before
        }

        /// Three fingers took the stroke for a gesture: the picture goes back to how the stroke found
        /// it, and the stroke's fingers do nothing more here. True when the zoom changed.
        @discardableResult
        mutating func silenced(zoom: inout StreamZoom) -> Bool {
            macSteps = []
            let was = owner
            owner = .gesture
            pair = []
            pairFrom = []
            pairLast = []
            // The Mac's pinch and turn end where they are: what the Mac did with them is its own.
            if was == .macPinch { closeMac() }
            // Only a zoom this stroke made: one changed meanwhile by something else (another source, a
            // new session) stays as it is.
            guard was == .picture, let before, let made, zoom == made, before != zoom else { return false }
            zoom = before
            return true
        }

        /// One step of the Mac's pinch and turn, the pair now at `now` (`macSteps`): each opens once its own
        /// measure from where the pair landed passes `pinchTravel`, with a began and then its catch-up, and
        /// from then on changes by what moved since its last step.
        private mutating func macStep(to now: [CGPoint]) {
            guard pairFrom.count == 2, now.count == 2 else { return }
            let spacing = Self.distance(now[0], now[1])
            guard spacing >= Self.minSpacing else { return }
            let angle = Self.angle(now[0], now[1])
            let landed = Self.distance(pairFrom[0], pairFrom[1])
            if let last = magnifyLast {
                if spacing != last {
                    macSteps.append(.magnify(.changed, amount: Double(spacing / last - 1)))
                    magnifyLast = spacing
                }
            } else if landed >= Self.minSpacing, abs(spacing - landed) >= Self.pinchTravel {
                if macAt == nil { macAt = Self.midpoint(pairFrom[0], pairFrom[1]) }
                macSteps.append(.magnify(.began, amount: 0))
                macSteps.append(.magnify(.changed, amount: Double(spacing / landed - 1)))
                magnifyLast = spacing
            }
            guard target.turns else { return }
            if let last = rotateLast {
                let turn = Self.turned(from: last, to: angle)
                if turn != 0 {
                    macSteps.append(.rotate(.changed, degrees: Self.macDegrees(turn)))
                    rotateLast = angle
                }
            } else if Self.turnTravel(from: pairFrom, to: now) >= Self.pinchTravel {
                if macAt == nil { macAt = Self.midpoint(pairFrom[0], pairFrom[1]) }
                macSteps.append(.rotate(.began, degrees: 0))
                macSteps.append(.rotate(.changed, degrees: Self.macDegrees(Self.turned(from: Self.angle(pairFrom[0], pairFrom[1]), to: angle))))
                rotateLast = angle
            }
        }

        /// The Mac's pinch and turn end, each that is open, the pinch first.
        private mutating func closeMac() {
            if magnifyLast != nil { macSteps.append(.magnify(.ended, amount: 0)); magnifyLast = nil }
            if rotateLast != nil { macSteps.append(.rotate(.ended, degrees: 0)); rotateLast = nil }
        }

        /// The two fingers down, in the order they landed.
        private mutating func formPair() {
            pair = at.keys.sorted()
            pairFrom = pair.compactMap { at[$0] }
            pairLast = pairFrom
        }

        /// How much two fingers' spacing changed, and how far their midpoint moved.
        static func change(from: [CGPoint], to: [CGPoint]) -> (spacing: CGFloat, travel: CGFloat) {
            guard from.count == 2, to.count == 2 else { return (0, 0) }
            let spacing = abs(distance(to[0], to[1]) - distance(from[0], from[1]))
            let travel = distance(midpoint(to[0], to[1]), midpoint(from[0], from[1]))
            return (spacing, travel)
        }

        static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
        /// The pair's angle in the pane (radians; the pane's y runs down, so it grows clockwise on screen).
        static func angle(_ a: CGPoint, _ b: CGPoint) -> CGFloat { atan2(b.y - a.y, b.x - a.x) }
        /// The turn from one angle to another, the shorter way round (-π to π); none between angles that are not
        /// numbers (never a touch's, and never a loop without end).
        static func turned(from: CGFloat, to: CGFloat) -> CGFloat {
            var d = to - from
            guard d.isFinite else { return 0 }
            while d > .pi { d -= 2 * .pi }
            while d <= -.pi { d += 2 * .pi }
            return d
        }
        /// How far two fingers' turn moved each of them about their midpoint (the arc at half their spacing
        /// now), to weigh against their spacing's change and their midpoint's travel.
        static func turnTravel(from: [CGPoint], to: [CGPoint]) -> CGFloat {
            guard from.count == 2, to.count == 2 else { return 0 }
            return abs(turned(from: angle(from[0], from[1]), to: angle(to[0], to[1]))) * distance(to[0], to[1]) / 2
        }
        /// A turn in the pane as the Mac's degrees: counterclockwise positive (NSEvent.rotation).
        static func macDegrees(_ turn: CGFloat) -> Double { -Double(turn) * 180 / .pi }
        static func midpoint(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
    }
}
