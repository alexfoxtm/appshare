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

    /// `floor` to five times `floor`: 1 to 5 in Fit.
    private(set) var scale: CGFloat = 1
    /// How far the scaled picture is moved, in the pane's points; zero at 1×.
    private(set) var offset: CGSize = .zero
    /// The pane the offset was made in: the last pinch's, or the last `resized(to:)`.
    private(set) var pane: CGSize = .zero
    /// Fit everywhere but Full Screen Mirror, which sets it from the viewer's choice.
    private(set) var framing: Framing = .fit
    /// The stream's size (any size of its shape). Zero: not known, and the pane stands for it.
    private(set) var picture: CGSize = .zero

    var isZoomed: Bool { scale > Self.minScale }

    /// The picture at 1× in a pane of `size`: fitted, as the stream's view draws it.
    func content(in size: CGSize) -> CGSize {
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

    /// The least scale in a pane of `size`: 1 in Fit, the cover scale in Fill.
    func floor(in size: CGSize) -> CGFloat {
        framing == .fill ? Self.coverScale(picture: picture, pane: size) : Self.minScale
    }

    /// The greatest: five times the floor.
    func ceiling(in size: CGSize) -> CGFloat { floor(in: size) * Self.maxScale }

    /// How far the picture may move at `scale` in a pane of `size` and still never show a bar on an axis it
    /// covers (centred on an axis it does not).
    func limits(scale: CGFloat, in size: CGSize) -> CGSize {
        let shown = content(in: size)
        return CGSize(width: max(0, (shown.width * scale - size.width) / 2),
                      height: max(0, (shown.height * scale - size.height) / 2))
    }

    /// The whole picture in this framing: Fit's whole picture, or Fill's covering one, centred.
    mutating func reset() {
        scale = floor(in: pane)
        offset = .zero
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
        let ratio = scale / max(Self.minScale, floor(in: pane))
        picture = next
        settleInside(scale: ratio * floor(in: pane), in: pane)
    }

    /// `scale` kept to the floor and ceiling of a pane of `size`, and the offset kept inside the picture.
    private mutating func settleInside(scale wanted: CGFloat, in size: CGSize) {
        let low = floor(in: size)
        scale = min(low * Self.maxScale, max(low, wanted))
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
        let low = floor(in: size)
        let oldScale = max(low, scale)
        var nextScale = min(low * Self.maxScale, max(low, oldScale * factor))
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
    mutating func settle() {
        let low = floor(in: pane)
        if scale < low * Self.wholeBelow { settleInside(scale: low, in: pane) }
    }

    /// The pane is another size (a turn, the other layout, Split View or Stage Manager, a fold of the
    /// iPhone Duo, Larger Picture's pane at the picture's shape): the zoom over the floor stays, and so
    /// does the point of the picture at the pane's middle (the offset in proportion, kept inside the edges).
    mutating func resized(to size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        defer { pane = size }
        guard pane.width > 0, pane.height > 0 else {
            settleInside(scale: max(scale, floor(in: size)), in: size)
            return
        }
        guard pane != size else { return }
        let ratio = scale / max(Self.minScale, floor(in: pane))
        offset = CGSize(width: offset.width * size.width / pane.width, height: offset.height * size.height / pane.height)
        settleInside(scale: ratio * floor(in: size), in: size)
    }

    /// A point of the pane on screen, back to where it is in the picture at 1×: what the input view
    /// takes as a fraction of the frame.
    func unzoomedPoint(_ point: CGPoint, in size: CGSize) -> CGPoint {
        guard isZoomed, size.width > 0, size.height > 0 else { return point }
        let cx = size.width / 2
        let cy = size.height / 2
        let s = max(Self.minScale, scale)
        return CGPoint(
            x: cx + (point.x - cx - offset.width) / s,
            y: cy + (point.y - cy - offset.height) / s
        )
    }

    /// Where a point of the picture at 1× shows on screen now (`unzoomedPoint`'s inverse).
    func zoomedPoint(_ point: CGPoint, in size: CGSize) -> CGPoint {
        guard isZoomed, size.width > 0, size.height > 0 else { return point }
        let cx = size.width / 2
        let cy = size.height / 2
        return CGPoint(x: cx + (point.x - cx) * scale + offset.width,
                       y: cy + (point.y - cy) * scale + offset.height)
    }

    /// The part of the picture at 1× that shows in a pane of `size`, in its points.
    func visibleRect(in size: CGSize) -> CGRect {
        let origin = unzoomedPoint(.zero, in: size)
        let s = max(Self.minScale, scale)
        return CGRect(x: origin.x, y: origin.y, width: size.width / s, height: size.height / s)
    }

    /// A scroll's movement on screen, in the picture's points at 1×: the content under the fingers
    /// moves as far as they do (a finger's, a trackpad's and a wheel's alike, as a zoomed scroll view's
    /// on iPadOS), whatever the zoom. Reverse Scrolling turns it around afterwards.
    func unzoomedDelta(_ delta: CGPoint) -> CGPoint {
        let s = max(Self.minScale, scale)
        return CGPoint(x: delta.x / s, y: delta.y / s)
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
            /// Three fingers: a gesture for the Mac (TrackpadGestures). The picture as the stroke found it.
            case gesture
        }

        /// How far two fingers' spacing changes, more than their midpoint moves, before the finger pan
        /// begins, for a pinch: the picture's.
        static let pinchTravel: CGFloat = 12
        /// Two fingers closer than this tell no scale (they are one on the glass).
        static let minSpacing: CGFloat = 1

        private(set) var owner: Owner = .none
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
        mutating func down(_ id: Int, at point: CGPoint, zoom: StreamZoom, panZoomedPicture: Bool = true) {
            if owner == .none {
                owner = .undecided
                before = zoom
            }
            at[id] = point
            guard owner == .undecided || owner == .picture, pair.count < 2, at.count == 2 else { return }
            formPair()
            if owner == .undecided, zoom.isZoomed, panZoomedPicture { owner = .picture }
        }

        /// Fingers move, one touch event's together (each id to where it is now): while the picture owns
        /// the stroke, its pair's move is one step of the pinch in a pane of `size`. True when the zoom
        /// changed.
        @discardableResult
        mutating func moved(_ moves: [Int: CGPoint], zoom: inout StreamZoom, in size: CGSize) -> Bool {
            var seen = false
            for (id, point) in moves where at[id] != nil {
                at[id] = point
                seen = true
            }
            guard seen, pair.count == 2, pair.contains(where: { moves[$0] != nil }),
                  let a = at[pair[0]], let b = at[pair[1]] else { return false }
            if owner == .undecided {
                let (spacing, travel) = Self.change(from: pairFrom, to: [a, b])
                guard spacing >= Self.pinchTravel, spacing > travel else { return false }
                owner = .picture   // a pinch: caught up from where the pair landed (pairLast == pairFrom)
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
            guard owner == .undecided else { return }
            if pair.count == 2, let a = at[pair[0]], let b = at[pair[1]] {
                let (spacing, travel) = Self.change(from: pairFrom, to: [a, b])
                if spacing > travel {
                    owner = .picture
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
            guard at.removeValue(forKey: id) != nil else { return false }
            if pair.contains(id) {
                pair = []
                pairFrom = []
                pairLast = []
                if owner == .picture, at.count == 2 { formPair() }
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
            let was = owner
            owner = .gesture
            pair = []
            pairFrom = []
            pairLast = []
            // Only a zoom this stroke made: one changed meanwhile by something else (another source, a
            // new session) stays as it is.
            guard was == .picture, let before, let made, zoom == made, before != zoom else { return false }
            zoom = before
            return true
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
        static func midpoint(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
    }
}
