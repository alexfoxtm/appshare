import Foundation
import CoreGraphics

// The iPhone Duo's posture, and the layout rules that follow from it (docs/iphone-duo-plan.md).
//
// Pure: Foundation and CoreGraphics only, so Tests/checks/duo compiles it with swiftc on its own. Its
// inputs come from DuoPostureReader.swift, which reads iOS 27.1's hinge (`onHingeChange`) and the
// fold's reserved region (`GeometryProxy.reservedRegions(kind: .division)`). Before iOS 27.1, and on
// any device without a hinge (every iPhone and iPad until the Duo), nothing is known and every rule
// here answers exactly as the size alone did before (`FoldInfo.inferred`).
//
// What the device reports, measured on the iOS 27.1 simulator (the plan's Facts): one window scene
// that moves between the displays as the hinge closes and opens; on the inner display (951×669 pt
// sideways, 669×951 upright) a `.division` region 40 pt wide down the middle of its longer side (the
// crease at 475.5, with 20 pt of margin each side), active exactly while the hinge is partly open
// (the book and laptop poses) and inactive open flat; on the cover (466×678, 678×466) none.

/// What a layout knows of a fold across it.
enum FoldInfo: Equatable {
    /// Nothing known (before iOS 27.1, a device without a hinge): the rules infer the half-folded
    /// Duo's crease from the screen's size alone, exactly as before.
    case inferred
    /// The device said: the band nothing interactive sits on while the display is half-folded (the
    /// fold's reserved region, margins included, in the layout's own space and clipped to it), or
    /// nil when nothing is folded across this screen (open flat, the cover).
    case known(CGRect?)

    /// The band, when the device said there is one.
    var band: CGRect? {
        if case .known(let band) = self { return band }
        return nil
    }

    /// A fold down the middle of a screen held sideways: the book pose.
    var verticalBand: CGRect? {
        guard let band, band.height > band.width else { return nil }
        return band
    }

    /// A fold across a screen held upright: the laptop pose.
    var horizontalBand: CGRect? {
        guard let band, band.width >= band.height else { return nil }
        return band
    }

    /// The two usable pages of a view intersected by the active fold.
    func pages(in bounds: CGRect) -> (leading: CGRect, trailing: CGRect)? {
        guard let band, bounds.intersects(band) else { return nil }
        if verticalBand != nil {
            let first = max(bounds.minX, band.minX)
            let second = min(bounds.maxX, band.maxX)
            return (CGRect(x: bounds.minX, y: bounds.minY, width: first - bounds.minX, height: bounds.height),
                    CGRect(x: second, y: bounds.minY, width: bounds.maxX - second, height: bounds.height))
        }
        let first = max(bounds.minY, band.minY)
        let second = min(bounds.maxY, band.maxY)
        return (CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: first - bounds.minY),
                CGRect(x: bounds.minX, y: second, width: bounds.width, height: bounds.maxY - second))
    }

    func preferredPage(in bounds: CGRect, minimumLeadingExtent: CGFloat) -> CGRect {
        guard let pages = pages(in: bounds) else { return bounds }
        let leading = verticalBand != nil ? pages.leading.width : pages.leading.height
        let trailing = verticalBand != nil ? pages.trailing.width : pages.trailing.height
        return leading >= minimumLeadingExtent || leading >= trailing ? pages.leading : pages.trailing
    }

    /// The reader reports SwiftUI's top-leading coordinates, including mirroring in RTL.
    func bookHeaderWidths(in width: CGFloat) -> (leading: CGFloat, trailing: CGFloat)? {
        verticalBand.map { ($0.minX, width - $0.maxX) }
    }

}

/// The posture as one screen of Sill sees it: the hinge, and the fold in that screen's own space.
struct DuoPosture: Equatable {
    /// The hinge as iOS 27.1 reports it (`DeviceHinge.Status`); `unknown` before iOS 27.1 and on a
    /// device without one.
    enum Hinge: String, Equatable {
        case unknown, closed, partiallyOpen, fullyOpen
    }

    /// The six poses, in duorig's words (Tests/duorig); `unknown` when nothing is known.
    enum Pose: String, Equatable {
        case unknown
        case book
        case laptop
        case flatLandscape = "flat-landscape"
        case flatPortrait = "flat-portrait"
        case closedUpright = "closed-upright"
        case closedSide = "closed-side"
    }

    var hinge: Hinge = .unknown
    /// The display's fold (its `.division` reserved region, margins included) in the screen's own
    /// space, in the way or not; nil on a display without one (the cover).
    var fold: CGRect? = nil
    /// Production layout follows the region even if the hinge callback is a frame behind.
    var divisionActive: Bool? = nil
    var occlusions: [CGRect] = []

    /// Keep an interactive control group in a single rectangular part of its page.
    func clearOfOcclusions(_ bounds: CGRect) -> CGRect {
        occlusions.reduce(bounds) { room, occlusion in
            let overlap = room.intersection(occlusion)
            guard !overlap.isNull, !overlap.isEmpty else { return room }
            let candidates = [
                CGRect(x: room.minX, y: room.minY, width: room.width, height: overlap.minY - room.minY),
                CGRect(x: room.minX, y: overlap.maxY, width: room.width, height: room.maxY - overlap.maxY),
                CGRect(x: room.minX, y: room.minY, width: overlap.minX - room.minX, height: room.height),
                CGRect(x: overlap.maxX, y: room.minY, width: room.maxX - overlap.maxX, height: room.height)
            ]
            return candidates.max { $0.width * $0.height < $1.width * $1.height } ?? room
        }
    }

    /// A toolbar keeps its full height and handles its fold in the safe interval's own coordinates.
    func toolbar(in bounds: CGRect) -> (room: CGRect, fold: FoldInfo) {
        let room = occlusions.reduce(bounds) { room, occlusion in
            let overlap = room.intersection(occlusion)
            guard !overlap.isNull, !overlap.isEmpty else { return room }
            let leading = CGRect(x: room.minX, y: room.minY, width: overlap.minX - room.minX, height: room.height)
            let trailing = CGRect(x: overlap.maxX, y: room.minY, width: room.maxX - overlap.maxX, height: room.height)
            return leading.width >= trailing.width ? leading : trailing
        }
        switch info(in: bounds.size) {
        case .inferred:
            return (room, .inferred)
        case .known(let band):
            guard let band else { return (room, .known(nil)) }
            let overlap = band.intersection(room)
            guard !overlap.isNull, !overlap.isEmpty else { return (room, .known(nil)) }
            return (room, .known(overlap.offsetBy(dx: -room.minX, dy: -room.minY)))
        }
    }

    static let unknown = DuoPosture()

    /// The overlay keeps its full backdrop and confines interactive content to one clear page.
    func overlayPage(in size: CGSize) -> CGRect {
        let bounds = CGRect(origin: .zero, size: size)
        let fold = info(in: size)
        guard let pages = fold.pages(in: bounds) else { return clearOfOcclusions(bounds) }
        let leading = clearOfOcclusions(pages.leading)
        let trailing = clearOfOcclusions(pages.trailing)
        let leadingArea = leading.width * leading.height
        let trailingArea = trailing.width * trailing.height
        if leadingArea == trailingArea {
            return fold.horizontalBand == nil ? leading : trailing
        }
        return leadingArea > trailingArea ? leading : trailing
    }

    /// Below the fold when there is room for the picker chrome and choices. A docked
    /// keyboard already shortens the reader's proposal, leaving the upper page as a fallback.
    func pickerPage(in size: CGSize, headerHeight: CGFloat, minimumHeight: CGFloat, minimumWidth: CGFloat) -> CGRect {
        let fold = info(in: size)
        guard fold.horizontalBand != nil,
              let pages = fold.pages(in: CGRect(origin: .zero, size: size)) else { return overlayPage(in: size) }
        var lower = pages.trailing
        let reserved = min(max(0, headerHeight), lower.height)
        lower.origin.y += reserved
        lower.size.height -= reserved
        let bottom = clearOfOcclusions(lower)
        let top = clearOfOcclusions(pages.leading)
        if bottom.width >= minimumWidth && bottom.height >= minimumHeight { return bottom }
        if top.width >= minimumWidth && top.height >= minimumHeight { return top }
        return top.width * top.height >= bottom.width * bottom.height ? top : bottom
    }

    enum BookSide {
        case leading, trailing
    }

    /// Pick a side in reader coordinates once for both the picture and trackpad.
    func bookPictureSide(in size: CGSize) -> BookSide? {
        guard let band = info(in: size).verticalBand else { return nil }
        return overlayPage(in: size).minX >= band.maxX ? .trailing : .leading
    }

    /// Only book mode narrows this reader; tabletop supplies its picture height upstream.
    func bookPicturePage(in size: CGSize, side: BookSide? = nil) -> CGRect {
        let bounds = CGRect(origin: .zero, size: size)
        let fold = info(in: size)
        guard fold.verticalBand != nil else { return bounds }
        guard let side, let pages = fold.pages(in: bounds) else { return overlayPage(in: size) }
        return clearOfOcclusions(side == .leading ? pages.leading : pages.trailing)
    }

    /// Fixtures without an SDK region use their simulated hinge state.
    var foldActive: Bool { fold != nil && (divisionActive ?? (hinge == .partiallyOpen)) }

    /// What the layout rules get for a screen of `size`.
    func info(in size: CGSize) -> FoldInfo {
        guard hinge != .unknown || foldActive else { return .inferred }
        guard foldActive, let fold else { return .known(nil) }
        let band = fold.intersection(CGRect(origin: .zero, size: size))
        return .known(band.isNull || band.isEmpty ? nil : band)
    }

    /// Which of the six poses a screen of `size` is in.
    func pose(_ size: CGSize) -> Pose {
        let sideways = size.width > size.height
        switch hinge {
        case .unknown: return .unknown
        case .closed: return sideways ? .closedSide : .closedUpright
        case .partiallyOpen: return sideways ? .book : .laptop
        case .fullyOpen: return sideways ? .flatLandscape : .flatPortrait
        }
    }

    /// The hinge open: Sill is on the inner display (the book, laptop and open flat poses).
    var onInnerDisplay: Bool { hinge == .partiallyOpen || hinge == .fullyOpen }

    /// The hinge to go by: what `onHingeChange` reported, or, before its first call (a frame or two
    /// after launch on a device, longer in the simulator), what the display's fold says where it has
    /// one (only the inner display does): in the way, half-folded; not, open flat. Neither: unknown,
    /// as on every device without a hinge, where no display has a fold.
    static func hinge(reported: Hinge, regionActive: Bool?) -> Hinge {
        guard reported == .unknown, let regionActive else { return reported }
        return regionActive ? .partiallyOpen : .fullyOpen
    }

    static func fromRegions(reported: Hinge, division: CGRect?, active: Bool?, occlusions: [CGRect]) -> Self {
        let resolved = hinge(reported: reported, regionActive: active)
        guard resolved != .unknown else { return .unknown }
        return Self(hinge: resolved, fold: division, divisionActive: active ?? false, occlusions: occlusions)
    }

    struct ScopedLaptop {
        let picture: CGRect
        let controls: CGRect
        let headerFits: Bool
        let keysBelow: Bool
    }

    /// The scoped menu opens from the trailing header (on the lower controls page in tabletop).
    func scopedSessionMenuIsCompact(in viewport: CGRect, controls: CGRect?) -> Bool {
        let page = controls.map { viewport.intersection($0) }
            ?? info(in: viewport.size).pages(in: viewport)?.trailing
            ?? viewport
        // The full popup's last row reached 486 pt on the 466 pt cover landscape.
        // Use the compact menu below 500 pt of usable page height.
        return clearOfOcclusions(page).height < 500
    }

    /// In laptop pose UIKit can report the entire bottom page as the keyboard. Only a measured
    /// glass leaves usable room there. The picture stays on its own side of the actual division.
    func scopedLaptop(size: CGSize, glass: KeyboardGlass?, headerHeight: CGFloat, keysHeight: CGFloat) -> ScopedLaptop? {
        let fold = info(in: size)
        guard fold.horizontalBand != nil, let pages = fold.pages(in: CGRect(origin: .zero, size: size)) else { return nil }
        // Either page under the floor: no split, so the caller shows one full picture (as Galaxy's FoldPosture).
        guard pages.leading.height >= Self.minimumFoldPane, pages.trailing.height >= Self.minimumFoldPane else { return nil }
        var lower = pages.trailing
        if let glass {
            lower.size.height = max(0, min(lower.maxY, glass.top ?? lower.minY) - lower.minY)
        }
        lower = clearOfOcclusions(lower)
        let keysBelow = keysHeight > 0 && lower.height >= keysHeight
        let headerRoom = lower.height - (keysBelow ? keysHeight : 0)
        let headerFits = headerRoom >= headerHeight && (glass == nil ||
            Self.keyboardRowFits(glassTop: lower.minY + headerRoom, controlsTop: lower.minY))
        return ScopedLaptop(picture: pages.leading, controls: lower, headerFits: headerFits, keysBelow: keysBelow)
    }

    /// Whether the stream screen hides the status bar: on the inner display in every pose (Noah,
    /// 2026-10-09: option 1 of the three the mock canvas drew side by side). Upright (the laptop
    /// pose, open flat upright) it would take 82 pt at the top out of the picture above the fold;
    /// sideways (the book pose, open flat sideways) an 84 pt strip at the side out of the picture's
    /// width, so Sill has all 951 pt and the book pose's bar keeps its regular size (`bookBar`). It
    /// stays on the cover, as on an iPhone, and on every other screen in every pose (the connect
    /// screen keeps the clock and the Wi-Fi it asks about). The alternatives: `pose == .laptop ||
    /// pose == .flatPortrait` here keeps it sideways; dropping StreamScreen's `.duoStatusBar` line
    /// keeps it everywhere.
    static func hidesStatusBar(_ pose: Pose) -> Bool {
        pose == .laptop || pose == .flatPortrait || pose == .book || pose == .flatLandscape
    }

    /// "book, the fold x 455.5–495.5 in the way, 951×669", for the DEBUG console.
    func describe(_ size: CGSize) -> String {
        func n(_ v: CGFloat) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.1f", Double(v)) }
        var words = pose(size).rawValue
        if let fold {
            let along = fold.height > fold.width ? "x \(n(fold.minX))–\(n(fold.maxX))" : "y \(n(fold.minY))–\(n(fold.maxY))"
            words += ", the fold \(along) " + (foldActive ? "in the way" : "flat")
        }
        return words + ", \(n(size.width))×\(n(size.height))"
    }
}

/// Where Full Screen Mirror's controls (Views, Fit or Fill, Keyboard, Display, Settings or Disconnect) go.
///
/// The open Duo held sideways has a system gutter at one side (84 pt on the inner display, with the status
/// pill at its top). iOS 27.1 fills that gutter with a navigation container's toolbar items, below the pill,
/// and reports it as `toolbarVerticalEdge`. There the controls become those toolbar items and the picture
/// takes the old top strip's height. Everywhere else they stay in the top strip as before: the cover (the
/// owner kept it), the inner display upright (Apple keeps horizontal bars there), every iPhone and iPad
/// (the system reports no vertical bar), and before iOS 27.1.
enum MirrorBarPlacement: Equatable {
    case topStrip
    case verticalBar

    /// `systemVerticalBar`: iOS 27.1 reports a vertical bar edge in this context (`toolbarVerticalEdge` is
    /// not nil). `hinge`: the Duo's (`unknown` off the Duo and before iOS 27.1). `size`: the mirror screen.
    static func of(systemVerticalBar: Bool, hinge: DuoPosture.Hinge, size: CGSize) -> MirrorBarPlacement {
        guard systemVerticalBar, hinge == .fullyOpen || hinge == .partiallyOpen,
              size.width > size.height else { return .topStrip }
        return .verticalBar
    }
}

/// The standalone Mirror's top strip at a width (ContentView's `mirrorModeBar`): the labelled row it
/// always had while everything fits; otherwise symbol controls, at least a finger's target, with the
/// actions that still do not fit in one menu and the view-only word under the row.
///
/// The strip's room is `DuoPosture.toolbar`'s page; `metrics` is the labelled row's, after
/// `BarMetrics.clearing` has handled the fold. Nothing here runs off the top strip: the system's
/// vertical bar lays its own items out.
struct MirrorTopStrip: Equatable {
    enum Action: String, CaseIterable, Equatable {
        case views, framing, keyboard, display, settings, disconnect
    }

    struct Metrics: Equatable {
        var buttonWidth: CGFloat
        var buttonHeight: CGFloat
        var gap: CGFloat
        var padding: CGFloat
    }

    /// The row's own metrics: the labelled ones it was given, or the symbol row's.
    var metrics: Metrics
    /// The row draws each control's word under its symbol.
    var labelled: Bool
    /// In the row, in bar order.
    var shown: [Action]
    /// In the row's one menu, in bar order.
    var menu: [Action]
    /// The view-only badge is in the row, after Views.
    var badgeInline: Bool
    /// The view-only badge is under the row: the symbol row has no room to spare for a word.
    var badgeOnItsOwnLine: Bool

    /// The least a control may be, a finger's target (AppShareDesign.MinTarget.ios).
    static let symbolTarget: CGFloat = 44
    /// The symbol row's gap.
    static let symbolGap: CGFloat = 8
    /// The view-only badge at the default type: its word, glyph and padding.
    static let badgeWidth: CGFloat = 88

    func shows(_ action: Action) -> Bool { shown.contains(action) }

    /// The row's width: every shown control, the menu (a control too) and the badge beside them.
    var width: CGFloat {
        let controls = CGFloat(shown.count + (menu.isEmpty ? 0 : 1))
        var width = metrics.padding * 2 + controls * metrics.buttonWidth + max(0, controls - 1) * metrics.gap
        if badgeInline { width += metrics.gap + Self.badgeWidth }
        return width
    }

    /// - Parameters:
    ///   - width: the strip's room.
    ///   - input: the Mirror has an input scope, so it has a Keyboard control.
    ///   - viewOnly: the badge shows.
    ///   - busy: a mode change or a lock is pending, so Disconnect shows.
    ///   - metrics: the labelled row's metrics.
    static func layout(width: CGFloat, input: Bool, viewOnly: Bool, busy: Bool, metrics: Metrics) -> MirrorTopStrip {
        var wanted: [Action] = [.views, .framing]
        if input { wanted.append(.keyboard) }
        wanted.append(contentsOf: [.display, .settings])
        if busy { wanted.append(.disconnect) }

        func rowWidth(_ controls: Int, _ button: CGFloat, _ gap: CGFloat) -> CGFloat {
            metrics.padding * 2 + CGFloat(controls) * button + CGFloat(max(0, controls - 1)) * gap
        }

        let labelledWidth = rowWidth(wanted.count, metrics.buttonWidth, metrics.gap)
            + (viewOnly ? metrics.gap + badgeWidth : 0)
        if labelledWidth <= width {
            return MirrorTopStrip(metrics: metrics, labelled: true, shown: wanted, menu: [],
                                  badgeInline: viewOnly, badgeOnItsOwnLine: false)
        }

        let symbol = Metrics(buttonWidth: symbolTarget, buttonHeight: symbolTarget, gap: symbolGap,
                             padding: metrics.padding)
        // The most controls the symbol row can hold.
        let capacity = max(0, Int(((width - 2 * symbol.padding + symbol.gap) / (symbol.buttonWidth + symbol.gap))
            .rounded(.down)))
        let mandatory: [Action] = [.views, .settings] + (busy ? [.disconnect] : [])
        var shown = mandatory
        var menu: [Action] = []
        if wanted.count > capacity {
            // One of the controls is the menu itself, so it takes a place: fill the rest first.
            for action in [Action.framing, .keyboard, .display]
            where wanted.contains(action) && shown.count + 2 <= capacity {
                shown.append(action)
            }
            menu = wanted.filter { !shown.contains($0) }
        } else {
            shown = wanted
        }
        shown = Action.allCases.filter { shown.contains($0) }
        return MirrorTopStrip(metrics: symbol, labelled: false, shown: shown, menu: menu,
                              badgeInline: false, badgeOnItsOwnLine: viewOnly)
    }
}

/// The picker measures its rail after navigation chrome, safe areas and the active fold.
struct ConnectedPickerLayout {
    let width: CGFloat
    let columns: Int

    init(size: CGSize, gutter: CGFloat, gap: CGFloat, minimumColumn: CGFloat, minimumHeight: CGFloat) {
        let available = min(960, max(0, size.width - 2 * gutter))
        columns = available >= 2 * minimumColumn + gap && size.height >= minimumHeight ? 2 : 1
        width = columns == 2 ? available : min(available, 560)
    }
}

/// The Choose a view subtitle. The Mac already advertises itself as "AppShare on <host>".
enum ViewerHostLine {
    static func subtitle(_ mac: String) -> String {
        let name = mac.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return "" }
        let prefix = "AppShare on "
        if name.range(of: prefix, options: [.anchored, .caseInsensitive]) != nil { return name }
        return prefix + name
    }
}

/// The chooser's room: the fold's clear page inside the reader's bounds.
///
/// A plain GeometryReader already receives the safe-area frame, so this does not subtract
/// `safeAreaInsets` again.
enum ViewerSafeRoom {
    static func rect(bounds: CGSize, page: CGRect) -> CGRect {
        let room = page.standardized.intersection(CGRect(origin: .zero, size: bounds))
        guard !room.isNull, room.width > 0, room.height > 0 else { return .zero }
        return room
    }
}

/// Choose a view's tiles. A tall portrait wraps into two columns when it is between a phone and an
/// iPad, or when the third card would not fit the safe width. A row that fits stays one row
/// (iPad, unfolded landscape, the cover on its side). Anything left over scrolls inside that width.
struct ViewerModeTiles: Equatable {
    var columns: Int
    var tileWidth: CGFloat
    var wraps: Bool
    var contentWidth: CGFloat

    /// `room` is the safe room, already inset. A portrait wraps when three cards do not fit it,
    /// and also when its width sits between a phone and an iPad.
    init(room: CGSize, gutter: CGFloat, gap: CGFloat, minimumTile: CGFloat,
         count: Int, regularWidth: Bool) {
        let count = max(1, count)
        let gutter = max(0, gutter)
        let gap = max(0, gap)
        let minimumTile = max(1, minimumTile)
        let roomWidth = max(0, room.width)
        let roomHeight = max(0, room.height)
        let capped = min(roomWidth, 720)
        let inner = max(0, capped - 2 * gutter)
        let fullInner = max(0, roomWidth - 2 * gutter)
        let fitted = count > 1 ? (inner - CGFloat(count - 1) * gap) / CGFloat(count) : inner
        let twoWidth = count > 1 ? (fullInner - gap) / 2 : fullInner
        let portrait = roomHeight > roomWidth + 0.5
        let threeFit = fitted + 0.5 >= minimumTile
        let twoFit = count >= 2 && twoWidth + 0.5 >= minimumTile
        // 520…768 pt is wider than a phone and narrower than an iPad, so a portrait there wraps even
        // when three cards would fit in one row. Any other portrait whose third card would not fit
        // wraps too. The reader's height is what remains under the Disconnect button, so this does
        // not wait for a full-screen height.
        let inBetween = roomWidth >= 520 && roomWidth < 768 && (regularWidth || roomWidth >= 560)
        let reflow = twoFit && portrait && (inBetween || !threeFit)
        if count >= 2 && reflow && twoWidth + 0.5 >= minimumTile {
            columns = 2
            tileWidth = twoWidth
            wraps = true
            contentWidth = roomWidth
            return
        }
        if fitted + 0.5 >= minimumTile {
            columns = count
            tileWidth = fitted
            wraps = false
            contentWidth = capped
            return
        }
        columns = count
        tileWidth = min(minimumTile, max(fullInner, 1))
        wraps = false
        contentWidth = roomWidth
    }
}

// MARK: - The laptop pose: the crease across a screen held upright

extension DuoPosture {
    /// The fold across a screen held upright, its top and bottom edges. Known: the band of the
    /// laptop pose, else none (open flat nothing pins the split). Inferred, as before iOS 27.1: the
    /// middle of a screen taller than wide, 600 to 740 pt wide and under 1100 tall (the half-folded
    /// Duo as Sill's first numbers, 710×1000, guessed it), as a band of no height.
    static func crease(_ size: CGSize, _ fold: FoldInfo) -> (top: CGFloat, bottom: CGFloat)? {
        switch fold {
        case .inferred:
            guard size.height > size.width, size.width >= 600, size.width < 740, size.height < 1100 else { return nil }
            return (size.height / 2, size.height / 2)
        case .known:
            guard let band = fold.horizontalBand else { return nil }
            return (band.minY, band.maxY)
        }
    }

    /// The room above a fold the device reported across the screen (the laptop pose), from the
    /// screen's top: the connect screen's column lives and scrolls there, so that a long list or a
    /// card never runs onto the fold. Nil for the inferred crease (as before iOS 27.1, where the
    /// column is only centred in the top half) and without a fold across.
    static func roomAboveFold(_ size: CGSize, _ fold: FoldInfo) -> CGFloat? {
        guard case .known = fold, let crease = crease(size, fold) else { return nil }
        return max(0, crease.top)
    }

    /// The portrait halves' split (the inner display upright, an iPad's window): how tall the
    /// picture's pane is, from the top, and where the controls begin.
    struct PortraitSplit: Equatable {
        var picture: CGFloat
        var controls: CGFloat
    }

    /// The picture pane's padding round the picture (PortraitStreamScreen's `picturePane.padding(8)`).
    static let paneInset: CGFloat = 8
    /// Open flat, the picture pane is never shorter than this, and leaves the trackpad at least that.
    static let minimumPane: CGFloat = 160
    static let minimumTrackpad: CGFloat = 200
    /// 16:10, the shape of most Macs' displays and windows.
    static let defaultAspect: CGFloat = 1.6
    /// Half-folded, the least a page beside the fold may be for the split to hold (Galaxy's
    /// `FoldPosture.MIN_PANE`, 48). Under it there is no split: one full picture, nothing on the band.
    static let minimumFoldPane: CGFloat = 48

    /// - Inferred (before iOS 27.1, an iPad): at the middle, as before.
    /// - The laptop pose (approved (b1)): the picture above the fold, the controls below it, at the
    ///   fold's real band (whole points, never into it). When either page would be under
    ///   `minimumFoldPane`, one full picture (`picture` and `controls` both the screen's height).
    /// - Open flat upright (approved (b2)): nothing pins the split. The pane takes the picture's
    ///   shape across the screen's width (`aspect`, width over height), between `minimumPane` and
    ///   what leaves the controls (`controls`, their rows but the trackpad) a `minimumTrackpad`; the
    ///   trackpad grows into the rest.
    static func portraitSplit(_ size: CGSize, _ fold: FoldInfo, aspect: CGFloat, controls: CGFloat) -> PortraitSplit {
        switch fold {
        case .inferred:
            let half = (size.height / 2).rounded()
            return PortraitSplit(picture: half, controls: half)
        case .known:
            if let band = fold.horizontalBand {
                let top = max(0, band.minY.rounded(.down))
                let bottom = min(size.height, band.maxY.rounded(.up))
                guard top >= minimumFoldPane, size.height - bottom >= minimumFoldPane else {
                    let full = max(0, size.height)
                    return PortraitSplit(picture: full, controls: full)
                }
                return PortraitSplit(picture: top, controls: max(top, bottom))
            }
            let pictureWidth = max(0, size.width - 2 * paneInset)
            let natural = (pictureWidth / max(aspect, 0.1)).rounded() + 2 * paneInset
            let most = max(0, size.height - controls - minimumTrackpad)
            let least = min(minimumPane, most)
            let pane = min(max(natural, least), most)
            return PortraitSplit(picture: pane, controls: pane)
        }
    }

    /// The pane's shape open flat: the picture's own (`video`, in pixels) while the Mac keeps the
    /// window's shape; 16:10 before there is a picture, and while the Mac fits the window to the pane
    /// (a window with Aa set, or on the virtual display), so the pane never follows a shape it gave
    /// the window itself (an app's least size would shrink the pane step by step).
    static func paneAspect(video: CGSize, fitsWindowToPane: Bool) -> CGFloat {
        guard !fitsWindowToPane, video.width > 0, video.height > 0 else { return defaultAspect }
        return video.width / video.height
    }
}

// MARK: - The inner display upright with the software keyboard up: the key row alone, or the toggle (#215)

extension DuoPosture {
    /// The software keyboard's glass as Sill knows it, in the screen's space: where it begins, or nil while
    /// Sill cannot tell (in the laptop pose, before a reading since the last change, or with only one that
    /// cannot be a keyboard).
    struct KeyboardGlass: Equatable {
        var top: CGFloat?
    }

    /// The top of `frame` when it can be the software keyboard's glass on a screen of `size`: as wide as the
    /// screen (within a point), down to its foot (within a point), of some height, and beginning under
    /// `controlsTop` (in the laptop pose the fold's lower edge: nothing of a keyboard is ever over it, and
    /// UIKit's page begins over it, at the fold's top edge); else nil.
    static func plausibleGlass(_ frame: CGRect?, size: CGSize, controlsTop: CGFloat) -> CGFloat? {
        guard let frame, frame.height > 0, abs(frame.width - size.width) <= 1, abs(frame.maxY - size.height) <= 1,
              frame.minY > controlsTop, frame.minY < size.height else { return nil }
        return frame.minY
    }

    /// Where the glass begins, in the screen's space; nil while no keyboard is up (`reported`, the top UIKit
    /// reports, nil or at or below the foot).
    /// - Open flat (`laptop` false) UIKit reports every keyboard as itself, live: its top.
    /// - In the laptop pose UIKit reports every keyboard as the whole lower page, (0, 455.5, 669×495.5) on
    ///   the Duo, whatever it draws at the foot (the English keyboard from 555, the emoji and Chinese
    ///   (Pinyin) ones from 506; the iOS 27.1 simulator), and the begin frame of a switch's report is UIKit's
    ///   last committed frame, the keyboard left or an older one. So only a reading tells: `read`, the begin
    ///   frame of the report Sill provokes by reloading its input views, which is the keyboard up at that
    ///   moment (KeyboardFrameMonitor), taken since the last change. None yet, or none that can be a
    ///   keyboard (`plausibleGlass`): not known.
    static func keyboardGlass(reported: CGFloat?, read: CGRect?, size: CGSize, controlsTop: CGFloat, laptop: Bool) -> KeyboardGlass? {
        guard let reported, reported < size.height else { return nil }
        guard laptop else { return KeyboardGlass(top: reported) }
        return KeyboardGlass(top: plausibleGlass(read, size: size, controlsTop: controlsTop))
    }

    /// The keyboard as its own views place it (KeyboardFrameMonitor's look, no side effects): of `frames`,
    /// the frames on the screen of the views in the scene's windows other than Sill's (the keyboard's: a
    /// container and the remote keyboard's placeholder, found by their geometry alone), the first as wide as
    /// the screen (within a point) and down to its foot whose top is more than a point under the top UIKit
    /// reports (`reported`). In the laptop pose UIKit reports the page (from the fold's top edge, 455.5)
    /// while these views sit where the keyboard is drawn, updated with each show and each switch as UIKit
    /// posts its report (the iOS 27.1 simulator: English 555, emoji 507 for a glass at 506); once anything
    /// has reloaded the input views they are the page as well, and tell nothing (nil).
    static func keyboardLook(_ frames: [CGRect], reported: CGRect?, screen: CGSize) -> CGRect? {
        guard let reported else { return nil }
        return frames.first { frame in
            frame.height > 0 && abs(frame.width - screen.width) <= 1 && abs(frame.maxY - screen.height) <= 1
                && frame.minY > reported.minY + 1 && frame.minY < screen.height
        }
    }

    /// Whether looks are off: UIKit's own report of the keyboard a switch left (`begin`, its frame as UIKit
    /// last committed it) begins more than 1.5 pt from where the last look put that keyboard (`lastLook`).
    /// On the simulator they agree within a point but around the emoji search, after which the views sit
    /// 9–10 pt under the glass (English read at 564 for a glass at 555).
    static func keyboardLookIsOff(lastLook: CGRect?, begin: CGRect?) -> Bool {
        guard let lastLook, let begin, begin.height > 0, !begin.isNull else { return false }
        return abs(lastLook.minY - begin.minY) > 1.5
    }

    /// When KeyboardFrameMonitor looks again after a change (each change restarts them), in seconds: looks
    /// cost nothing, and a late update of the keyboard's views must not matter.
    static let keyboardLookDelays: [Double] = [0.02, 0.06, 0.15, 0.4, 1, 2]
    /// How long after UITextInputMode's notification a switch's own report may come (55–190 ms on the
    /// simulator) before the keyboard is read by reloads instead: a switch with no report (the emoji search
    /// left; two keyboards of one height) leaves the keyboard's views where they were.
    static let keyboardSwitchReportWait: Double = 0.4

    /// Whether the key row fits between the controls' top and a glass at `glassTop` (both on the same
    /// screen): caps of `keyboardRowLeast` with `keyboardRowMargins` of black.
    static func keyboardRowFits(glassTop: CGFloat, controlsTop: CGFloat) -> Bool {
        glassTop - controlsTop >= keyboardRowLeast + keyboardRowMargins
    }

    /// What Sill remembers of the keyboards it has read in the laptop pose, to decide at once at a show or a
    /// switch and let the reading that follows correct it (KeyboardFrameMonitor): the height of each input
    /// mode's letters keyboard as last read (`letters`, by `keyboardHintKey`: the mode and the screen's width),
    /// and the height of the other keyboard a switch within one mode brings (`other`, by the width: the emoji
    /// keyboard; iOS 27's emoji keyboard is no input mode of its own) as last read. Filled only by readings,
    /// never by hand, and trusted only until the next reading; kept across launches (`Sill.keyboardHints`,
    /// never sent).
    struct KeyboardHints: Equatable, Codable {
        var letters: [String: Double] = [:]
        var other: [String: Double] = [:]
    }

    /// What came before a reading, for what it teaches and what to assume: a show, a switch to another input
    /// mode (the Globe key), a switch within the mode (😀, ABC, the emoji search), anything else (a fold,
    /// coming back to the front).
    enum KeyboardCause: Equatable { case show, modeChange, sameMode, other }

    static func keyboardHintKey(mode: String?, width: CGFloat) -> String { "\(mode ?? "")@\(Int(width.rounded()))" }
    static func keyboardWidthKey(_ width: CGFloat) -> String { "@\(Int(width.rounded()))" }

    /// Two keyboard heights are the same keyboard within 1.5 pt (a look puts the emoji keyboard at 444 where
    /// a reload reads 445).
    static func sameKeyboard(_ a: Double?, _ b: Double?) -> Bool {
        guard let a, let b else { return false }
        return abs(a - b) < 1.5
    }

    /// The hints after a reading of `height`, `cause` the change before it and `before` the height read
    /// before that change: a show's or another input mode's first reading is the mode's letters keyboard
    /// (unless it is the other keyboard as last read: iOS may bring that back at a show); after a switch
    /// within the mode, a reading that is neither the keyboard before it nor the letters keyboard is the
    /// other one. Anything else teaches nothing.
    static func keyboardHints(_ hints: KeyboardHints, after height: Double, cause: KeyboardCause, before: Double?,
                              key: String, widthKey: String) -> KeyboardHints {
        var learned = hints
        switch cause {
        case .show, .modeChange:
            if sameKeyboard(height, hints.other[widthKey]), !sameKeyboard(height, hints.letters[key]) { return hints }
            learned.letters[key] = height
        case .sameMode:
            guard !sameKeyboard(height, before), !sameKeyboard(height, hints.letters[key]) else { return hints }
            learned.other[widthKey] = height
        case .other:
            return hints
        }
        return learned
    }

    /// The keyboard height to assume at once at a change, before it is read (nil: none): a show, or a switch
    /// to another input mode: that mode's letters keyboard; a switch within the mode: from its letters
    /// keyboard the other one, from anything else its letters keyboard (ABC; the emoji search, which the
    /// reading that follows closes).
    static func keyboardPrediction(cause: KeyboardCause, current: Double?, hints: KeyboardHints, key: String, widthKey: String) -> Double? {
        switch cause {
        case .show, .modeChange: return hints.letters[key]
        case .sameMode:
            guard let letters = hints.letters[key] else { return nil }
            return sameKeyboard(current, letters) ? hints.other[widthKey] : letters
        case .other: return nil
        }
    }

    /// What started the readings: a report of the keyboard animating (`animating`, a will-show or
    /// will-change with its animation's duration: the keyboard coming), the report that ends that animation
    /// (`animated`: did-show, did-change), or anything else (a switch, a fold, coming back to the front, a
    /// report without an animation).
    enum KeyboardChange: Equatable {
        case animating(Double)
        case animated
        /// The screen folded into the laptop pose with the keyboard up (or unfolded).
        case fold
        case other
    }

    /// When KeyboardFrameMonitor reloads the input views to read the keyboard after a change, in seconds
    /// after it (each change restarts them), in the world where only a reload tells (the keyboard's views
    /// are the page: something reloaded the input views before): a reload made while the keyboard animates
    /// is never answered (the iOS 27.1 simulator), so a coming keyboard is read as its animation ends (the
    /// did-show), with reloads after the animation's length in case that report never comes; after a
    /// switch every 40–70 ms from 50 ms on (the first reload that runs after UITextInputMode's notification,
    /// 60–120 ms after it, already returns the keyboard brought), the early ones only until a reading differs
    /// from the glass before the change and one more confirms it (`keyboardReadsAgain`); then two late ones,
    /// always, so that a late or missing report does not matter.
    static func keyboardReadDelays(after change: KeyboardChange) -> [Double] {
        switch change {
        case .animating(let duration): return [duration + 0.02, duration + 0.1, 1.5, 2.5]
        case .animated: return [0.01, 0.06, 1, 2]
        case .fold: return [0.15, 0.3, 0.45, 0.6, 0.8, 1, 1.5, 2]
        case .other: return [0.05, 0.09, 0.13, 0.18, 0.25, 0.32, 1, 2]
        }
    }

    /// How long nothing stands in while the first reading after a change is on its way (`keyboardSettle`;
    /// after a fold longer: the first readings there are stale, `keyboardReadingIsStale`).
    static func keyboardSettle(after change: KeyboardChange) -> Double { change == .fold ? 1.2 : keyboardSettle }

    /// After a fold (`staleUntil`, two seconds), UIKit's reload report goes on giving the keyboard as it was in
    /// the other pose for about a second (open flat's English (0, 640, 669×311) and emoji (0, 553, 669×398) in
    /// the laptop pose; the iOS 27.1 simulator, 2026-11-11): a reading within half a point of the frame UIKit
    /// reported before the fold (`staleFrame`) is that, and no reading.
    static func keyboardReadingIsStale(_ begin: CGRect, staleFrame: CGRect?, at: Double, staleUntil: Double) -> Bool {
        guard let staleFrame, at < staleUntil else { return false }
        return abs(begin.minY - staleFrame.minY) < 0.5 && abs(begin.height - staleFrame.height) < 0.5
    }
    /// The late reloads of `keyboardReadDelays` (at a second and more): always made.
    static let keyboardLateRead: Double = 1

    /// A report this soon after Sill reloaded its input views is that reload's (25–70 ms on the simulator),
    /// so its begin frame is the reading (`keyboardReportIsReading`).
    static let keyboardReadWindow: Double = 0.5
    /// How long after the first of a run of changes nothing stands in while a reading is on its way, at
    /// most: then the toggle, if there is still no reading.
    static let keyboardSettle: Double = 0.8

    /// Whether a keyboard report at `at` is the reading of the reload Sill made at `reloadedAt` (nil: none
    /// since the last change, UITextInputMode's notification among the changes): within
    /// `keyboardReadWindow`, with a begin frame (`begin`) of some height, not animated (a reload's report has
    /// no animation; a show's has, and a reload made while the keyboard comes is not answered), and never a
    /// hide. Anything else is a change.
    static func keyboardReportIsReading(at: Double, reloadedAt: Double?, hiding: Bool, animated: Bool, begin: CGRect?) -> Bool {
        guard !hiding, !animated, let begin, begin.height > 0, !begin.isNull, let reloadedAt, at >= reloadedAt else { return false }
        return at - reloadedAt < keyboardReadWindow
    }

    /// Whether an early reload is still needed after the readings since the last change (`readings`, one per
    /// reload that was answered, oldest first): while none differs from the glass before the change (`before`,
    /// within half a point; none before: any reading differs), and once more after the first that does, to
    /// confirm it. A reading equal to the glass on screen changes nothing on screen.
    static func keyboardReadsAgain(_ readings: [CGRect], before: CGRect?) -> Bool {
        func same(_ a: CGRect, _ b: CGRect?) -> Bool {
            guard let b else { return false }
            return abs(a.minY - b.minY) < 0.5 && abs(a.height - b.height) < 0.5 && abs(a.width - b.width) < 0.5
        }
        guard let first = readings.firstIndex(where: { !same($0, before) }) else { return true }
        return readings.count - first < 2
    }

    /// The key row alone above the keyboard (Noah, 2026-10-27, "Let's start with A"): in the laptop pose its
    /// caps as tall as the room under the fold allows less 8 (`keyboardRowMargins`), at most
    /// `keyboardRowMost`, with as much black above as below; open flat `keyboardRowFlat` tall, 4 pt above the
    /// glass (`keyboardRowGlassGap`).
    static let keyboardRowMost: CGFloat = 58
    static let keyboardRowMargins: CGFloat = 8
    /// The least caps: Apple's least touch target (44 pt, the Human Interface Guidelines' "Buttons"). A room
    /// under 52 in the laptop pose (44 and the 8 of black) gets no row but the toggle: the 445 pt keyboards
    /// (emoji, Chinese Pinyin; their glass at 506, 10 pt under the fold).
    static let keyboardRowLeast: CGFloat = 44
    /// Open flat, the caps of the row under the English keyboard in the laptop pose (4 + 51 + 4), and the
    /// black between them and the glass.
    static let keyboardRowFlat: CGFloat = 51
    static let keyboardRowGlassGap: CGFloat = 4
    /// Between the row's caps (twelve ≈ 48 pt wide across 641; the halves' key row keeps its 8).
    static let keyboardRowGap: CGFloat = 6
    /// The toggle (Noah, 2026-11-10: "surface a small toggle on the top screen for the keyboard, and thats
    /// it"): a 44 pt button, its bottom 8 pt above the picture pane's bottom edge, in its leading corner.
    static let keyboardToggleSize: CGFloat = 44
    static let keyboardToggleInset: CGFloat = 8

    /// What stands in for the window bar and the key row while the person's software keyboard covers them.
    struct KeyboardStandIn: Equatable {
        /// The key row alone, its caps in the screen's space; nil where it would not be in view.
        var row: CGRect?
        /// The Keyboard toggle on the picture's corner (`keyboardToggle`), which puts the keyboard away.
        var toggle: Bool
    }

    /// The inner display held upright while the person's software keyboard is up and its glass leaves the
    /// window bar and the key row no room (`standardRows`, what they take from `controlsTop`):
    /// - The laptop pose (the fold across, `controlsTop` its lower edge, 496): while the room under the fold
    ///   to the glass holds caps of `keyboardRowLeast` with 8 of black, the key row there, its caps the room
    ///   less 8, at most 58, the black above and below alike (whole points above, the odd point below):
    ///   4 + 51 + 4 under the Duo's English keyboard (59 pt), 4 + 44 + 4 at 52, 8 + 58 + 8 at 74. Else the
    ///   toggle: the emoji keyboard and Pinyin (445 pt, the glass at 506, 10 pt under the fold). Noah,
    ///   2026-11-10: "If the keyboard is regular as we have done, we keep the compact view. If for some
    ///   reason that would be covered up (i.e. emoji keyboard) surface a small toggle on the top screen".
    /// - Open flat (no fold across; `controlsTop` the picture pane's foot): UIKit reports the keyboard as
    ///   itself, so the key row stands `keyboardRowGlassGap` above its glass, `keyboardRowFlat` tall, never
    ///   above `controlsTop`; with no room for 44 pt caps there, the toggle.
    /// - The glass not known (`glass.top` nil): the toggle; while `settling` (a reading is on its way, at
    ///   most a moment after a change: KeyboardFrameMonitor), nothing in their place yet, so that neither the
    ///   toggle nor the row flashes before the reading puts the right one there.
    /// Nil, the halves as they are, off the inner display upright (the book pose, the cover, before
    /// iOS 27.1, an iPad), without a keyboard, and while the keyboard leaves the rows in view.
    static func keyboardStandIn(size: CGSize, fold: FoldInfo, controlsTop: CGFloat, glass: KeyboardGlass?,
                                standardRows: CGFloat, sides: CGFloat, settling: Bool = false) -> KeyboardStandIn? {
        guard case .known(let band) = fold, band == nil || fold.horizontalBand != nil, size.height > size.width,
              let glass else { return nil }
        let width = max(0, size.width - 2 * sides)
        guard let top = glass.top else { return KeyboardStandIn(row: nil, toggle: !settling) }
        guard top < size.height else { return nil }
        let room = top - controlsTop
        guard room < standardRows else { return nil }
        if fold.horizontalBand != nil {
            guard room - keyboardRowMargins >= keyboardRowLeast else { return KeyboardStandIn(row: nil, toggle: true) }
            let caps = min(keyboardRowMost, room - keyboardRowMargins)
            let above = ((room - caps) / 2).rounded(.down)
            return KeyboardStandIn(row: CGRect(x: sides, y: controlsTop + above, width: width, height: caps), toggle: false)
        }
        let caps = min(keyboardRowFlat, room - keyboardRowGlassGap)
        guard caps >= keyboardRowLeast else { return KeyboardStandIn(row: nil, toggle: true) }
        return KeyboardStandIn(row: CGRect(x: sides, y: top - keyboardRowGlassGap - caps, width: width, height: caps), toggle: false)
    }

    /// The toggle's place: inside the picture's pane (its drawn foot at `paneBottom`) at its bottom leading
    /// corner, its leading edge on the key row's (`sides` from the screen's leading edge): the left corner, and
    /// in a right-to-left layout the right one (PortraitStreamScreen places it from the leading edge). The
    /// clipboard's "Paste on ‹Mac›" chip takes the pane's bottom trailing corner (ClipboardPolicy.chipCorner),
    /// so the two never meet there (Noah, 2026-11-11: "Move the keyboard icon to the left corner instead").
    static func keyboardToggle(paneBottom: CGFloat, sides: CGFloat) -> CGRect {
        CGRect(x: sides, y: paneBottom - keyboardToggleInset - keyboardToggleSize,
               width: keyboardToggleSize, height: keyboardToggleSize)
    }

    /// The clipboard chip's widest in the stream's pane (`panel`, in the stream screen's space), so that it never
    /// covers the Keyboard toggle (Noah, 2026-11-11: the two must never overlap). The pane less 8 on each side,
    /// as always; while the toggle shows in the pane's bottom band (`toggle`, in the same space; the chip's own
    /// corner is the other bottom one), at most the room beside the toggle on the chip's side (the wider side,
    /// whichever way the layout runs) less 8 at the pane's edge and 8 clear of the toggle. The chip's title
    /// truncates in the middle on its one line, so a long Mac name only shortens.
    static func clipboardChipMaxWidth(panel: CGRect, toggle: CGRect?) -> CGFloat {
        let most = max(0, panel.width - 16)
        guard let toggle, toggle.intersects(panel), toggle.maxY > panel.maxY - 120 else { return most }
        let beside = max(panel.maxX - toggle.maxX, toggle.minX - panel.minX)
        return min(most, max(0, beside - 16))
    }

    /// A cap's width when `count` caps share `width` with the row's gaps.
    static func keyboardRowCap(count: Int, width: CGFloat) -> CGFloat {
        guard count > 0 else { return 0 }
        return (width - CGFloat(count - 1) * keyboardRowGap) / CGFloat(count)
    }
}

// MARK: - The book pose: the fold down the middle of a screen held sideways

extension DuoPosture {
    /// The landscape bar in the book pose (approved (a)): Apps, the thumbnails, then the right group
    /// of buttons against the trailing edge, and nothing on the fold's band.
    struct BookBar: Equatable {
        var buttonWidth: CGFloat
        var gap: CGFloat
        /// The strip's width, so that it ends a gap short of the band; nil when there is no band in
        /// the bar (the strip as before).
        var stripWidth: CGFloat?
        /// Whether the right group begins past the band (false only when no step makes it).
        var clears: Bool
    }

    /// The least gap the right group steps down to.
    static let minimumGap: CGFloat = 6

    /// The bar `width` wide, its `padding` at each end, its buttons `buttonWidth` wide with `gap`
    /// between everything, and a right group of `buttons` (Menus may come: count it). The group
    /// keeps its size while it begins past the band; else it takes `compactButtonWidth` (the
    /// approved step), then smaller gaps, down to `minimumGap`. The strip ends a gap short of the
    /// band. (Settings, a panel under the bar's end until 2026-11-18, is a whole-screen pane now, which keeps
    /// off the band by itself: SettingsPane.)
    static func bookBar(width: CGFloat, fold: FoldInfo, padding: CGFloat, gap: CGFloat, buttonWidth: CGFloat,
                        compactButtonWidth: CGFloat, buttons: Int) -> BookBar {
        let unchanged = BookBar(buttonWidth: buttonWidth, gap: gap, stripWidth: nil, clears: true)
        guard let band = fold.verticalBand, buttons > 0, band.minX > padding, band.maxX < width - padding else { return unchanged }
        let count = CGFloat(buttons)
        func start(_ button: CGFloat, _ g: CGFloat) -> CGFloat { width - padding - count * button - (count - 1) * g }
        var button = buttonWidth, g = gap
        if start(button, g) < band.maxX { button = min(button, compactButtonWidth) }
        if start(button, g) < band.maxX, buttons > 1 {
            let room = ((width - padding - count * button - band.maxX) / (count - 1)).rounded(.down)
            g = max(minimumGap, min(g, room))
        }
        let stripStart = padding + button + g          // after Apps
        let strip = max(0, band.minX - g - stripStart)
        return BookBar(buttonWidth: button, gap: g, stripWidth: strip, clears: start(button, g) >= band.maxX)
    }

    /// Something `width` wide at `x` on a screen `screenWidth` wide, kept off a vertical fold's band
    /// (a tour card): moved as little as it takes, against the fold, onto the page its middle is on
    /// (the leading one on a tie) when that page holds it within `margin` of the screen's edge, else
    /// onto the other page when that one does; unchanged when it is clear of the band, or when no
    /// page holds it.
    static func offTheFold(x: CGFloat, width: CGFloat, screenWidth: CGFloat, margin: CGFloat, fold: FoldInfo) -> CGFloat {
        guard let band = fold.verticalBand, x < band.maxX, x + width > band.minX else { return x }
        let leadingFits = width <= band.minX - margin
        let trailingFits = width <= screenWidth - margin - band.maxX
        let leading = band.minX - width, trailing = band.maxX
        if x + width / 2 <= band.midX {
            if leadingFits { return leading }
            if trailingFits { return trailing }
        } else {
            if trailingFits { return trailing }
            if leadingFits { return leading }
        }
        return x
    }

    /// Where the window lights' menu goes (WindowLightsMenu), `size` and centred on its thumbnail at
    /// `x`, on the side `below` says, `gap` from it: kept off the fold, beside a vertical one onto a
    /// page (`offTheFold`, 8 pt from the screen's edge), and below its thumbnail when above it would
    /// sit on a horizontal one (the laptop pose, whose window bar is just under the fold).
    static func lightsMenu(x: CGFloat, below: Bool, thumbnail: CGRect, size: CGSize, gap: CGFloat, screenWidth: CGFloat,
                           fold: FoldInfo) -> (x: CGFloat, y: CGFloat, below: Bool) {
        func rect(below: Bool) -> CGRect {
            CGRect(x: x - size.width / 2, y: below ? thumbnail.maxY + gap : thumbnail.minY - gap - size.height,
                   width: size.width, height: size.height)
        }
        var down = below
        if !down, let band = fold.horizontalBand, rect(below: false).intersects(band) { down = true }
        let left = offTheFold(x: x - size.width / 2, width: size.width, screenWidth: screenWidth, margin: 8, fold: fold)
        return (left + size.width / 2, rect(below: down).midY, down)
    }

    /// The page beside a vertical fold that `target`'s middle is on (the leading one on a tie, as
    /// `offTheFold` decides), less the margin at the screen's edge: the most a card about it may be
    /// wide, so that it stays beside what it points at (with the status bar's strip shown, 867 pt,
    /// the trailing page is 355.5 and a 360 pt card about Settings would otherwise go to the far
    /// page). Without a target, the wider page. Nil without a vertical fold.
    static func pageWidth(screenWidth: CGFloat, margin: CGFloat, fold: FoldInfo, for target: CGRect? = nil) -> CGFloat? {
        guard let band = fold.verticalBand else { return nil }
        let leading = max(0, band.minX - margin), trailing = max(0, screenWidth - margin - band.maxX)
        guard let target, !target.isNull else { return max(leading, trailing) }
        return target.midX <= band.midX ? leading : trailing
    }

    /// The connect screen's column across the book pose's fold: centred in the leading page while
    /// it holds the column with 16 pt each side; elsewhere, as before, centred in the screen (at
    /// least 16 pt from its leading edge).
    static func columnX(columnWidth: CGFloat, screenWidth: CGFloat, fold: FoldInfo) -> CGFloat {
        let centred = max(16, (screenWidth - columnWidth) / 2)
        guard let band = fold.verticalBand, columnWidth + 32 <= band.minX else { return centred }
        return max(16, (band.minX - columnWidth) / 2)
    }

    /// The leading page's width, for content placed on it (the pairing overlay), when a vertical
    /// fold divides the screen.
    static func leadingPage(_ fold: FoldInfo) -> CGFloat? {
        fold.verticalBand.map { max(0, $0.minX) }
    }
}

// MARK: - The harness's stand-in (ContentView's -SillLayout and -SillHinge)

extension DuoPosture {
    /// The named space a harness's fake display defines, in which its stand-in fold is given.
    static let displaySpace = "sill.display"

    /// The hinge `-SillHinge closed|half|flat` stands in for.
    static func hinge(argument: String?) -> Hinge? {
        switch argument?.lowercased() {
        case "closed"?: return .closed
        case "half"?: return .partiallyOpen
        case "flat"?: return .fullyOpen
        default: return nil
        }
    }

    /// The fold the inner display reports, for the stand-in: 40 pt (20 each side of the crease)
    /// across the middle of the screen's longer side, in the display's own space.
    static func standInFold(_ size: CGSize) -> CGRect {
        size.width > size.height ? CGRect(x: size.width / 2 - 20, y: 0, width: 40, height: size.height)
                                 : CGRect(x: 0, y: size.height / 2 - 20, width: size.width, height: 40)
    }

    /// The safe area (top, leading, bottom, trailing) each of the Duo's displays gives Sill, as the
    /// probe measured it on the iOS 27.1 simulator: the inner display with its status bar, a strip
    /// of 84 pt at the side sideways and 82 at the top upright, and the home indicator's 34; with the
    /// status bar hidden (the stream screen on the inner display, `hidesStatusBar`), the 34 alone; the cover its
    /// camera's 84 pt strip at the right upright and at the left on its side (the duorig pose
    /// closed-side), and the 34, either way. Nil for any other size.
    static func displayInsets(_ size: CGSize, statusBarHidden: Bool = false) -> (top: CGFloat, leading: CGFloat, bottom: CGFloat, trailing: CGFloat)? {
        switch (size.width, size.height) {
        case (951, 669): return statusBarHidden ? (0, 0, 34, 0) : (0, 0, 34, 84)
        case (669, 951): return statusBarHidden ? (0, 0, 34, 0) : (82, 0, 34, 0)
        case (466, 678): return (0, 0, 34, 84)
        case (678, 466): return (0, 84, 34, 0)
        default: return nil
        }
    }
}

extension DuoPosture {
    /// Apps beside that app's windows, or one column. A vertical fold uses its two pages when each
    /// can hold a pane. Otherwise a regular-width page wide enough for both splits inside that page
    /// (the lower tabletop page, or the upper one when the keyboard crowds it). Compact width stays
    /// one column, including a closed cover held sideways.
    enum PickerLevels: Equatable {
        case stack(CGRect)
        case beside(list: CGRect, detail: CGRect)
    }

    func pickerLevels(in size: CGSize, regularWidth: Bool, headerHeight: CGFloat, minimumHeight: CGFloat,
                      minimumWidth: CGFloat, minimumPane: CGFloat, gutter: CGFloat) -> PickerLevels {
        let bounds = CGRect(origin: .zero, size: size)
        let fold = info(in: size)
        if let band = fold.verticalBand, band.width > 0, let pages = fold.pages(in: bounds) {
            let list = clearOfOcclusions(pages.leading)
            let detail = clearOfOcclusions(pages.trailing)
            if list.width >= minimumPane && detail.width >= minimumPane &&
                list.height >= minimumHeight && detail.height >= minimumHeight {
                return .beside(list: list, detail: detail)
            }
        }
        let page = pickerPage(in: size, headerHeight: headerHeight, minimumHeight: minimumHeight, minimumWidth: minimumWidth)
        guard regularWidth else { return .stack(page) }
        let gap = max(0, gutter)
        guard page.width >= 2 * minimumPane + gap, page.height >= minimumHeight else { return .stack(page) }
        let preferred = (page.width * 0.4).rounded(.down)
        let listWidth = min(max(minimumPane, preferred), page.width - minimumPane - gap)
        let list = CGRect(x: page.minX, y: page.minY, width: listWidth, height: page.height)
        let detailX = page.minX + listWidth + gap
        let detail = CGRect(x: detailX, y: page.minY, width: page.maxX - detailX, height: page.height)
        return .beside(list: list, detail: detail)
    }

    /// A card in one clear page of `bounds`. Each inset is that physical edge. An active division
    /// keeps the card off the band; without one, the card is centred in the safe rect.
    static func shareCard(bounds: CGRect, top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat,
                          division: CGRect?, card: CGSize, margin: CGFloat) -> CGRect {
        let usable = CGRect(x: bounds.minX + left, y: bounds.minY + top,
                            width: max(0, bounds.width - left - right),
                            height: max(0, bounds.height - top - bottom))
        func place(_ page: CGRect) -> CGRect {
            let inset = max(0, margin)
            let roomW = max(0, page.width - 2 * inset)
            let roomH = max(0, page.height - 2 * inset)
            let width = min(max(0, card.width), roomW)
            let height = min(max(0, card.height), roomH)
            let x = min(max(page.midX - width / 2, page.minX + inset), page.maxX - inset - width)
            let y = min(max(page.midY - height / 2, page.minY + inset), page.maxY - inset - height)
            return CGRect(x: x, y: y, width: width, height: height)
        }
        guard let division, !division.isNull, !division.isEmpty, usable.intersects(division),
              let pages = FoldInfo.known(division).pages(in: usable) else {
            return place(usable)
        }
        let horizontal = division.width >= division.height
        let choices = [pages.leading, pages.trailing].filter { $0.width > 0 && $0.height > 0 }
        func holds(_ page: CGRect) -> Bool {
            page.width >= card.width + 2 * margin && page.height >= card.height + 2 * margin
        }
        let ranked = choices.sorted { a, b in
            let areaA = a.width * a.height
            let areaB = b.width * b.height
            if areaA != areaB { return areaA > areaB }
            return horizontal ? a.minY > b.minY : a.minX < b.minX
        }
        let page = ranked.first(where: holds) ?? ranked.first ?? usable
        return place(page)
    }

    /// The visible row after the picker swaps its one-column and two-column subtrees.
    /// Nil when that row has left the list, so the new subtree starts at the top.
    static func restoredPickerAnchor(_ anchor: String?, in ids: [String]) -> String? {
        guard let anchor, ids.contains(anchor) else { return nil }
        return anchor
    }

    /// Restores the visible row across a stack/beside switch from both pinned sections
    /// (Last Shared, Favorites) and the main grid.
    static func restoredPickerAnchor(_ anchor: String?, pinned: [String], items: [String]) -> String? {
        if let hit = restoredPickerAnchor(anchor, in: pinned) { return hit }
        return restoredPickerAnchor(anchor, in: items)
    }

    /// What a tap on an app row does. One window in a single column shares it. On the two-page picker
    /// (the Duo's other page, or a wide page split beside the list) the tap shows that app's windows,
    /// including when there is only one, so the other page leaves "Choose an app".
    enum AppPickerChoice: Equatable {
        case share
        case showWindows
    }

    static func appPickerChoice(windowCount: Int, beside: Bool) -> AppPickerChoice {
        if windowCount == 1 && !beside { return .share }
        return .showWindows
    }

    /// Interface orientation of an Apple window scene, decoupled from UIKit so pure checks can test it.
    enum InterfaceOrientation: Equatable {
        case unknown
        case portrait
        case portraitUpsideDown
        case landscapeLeft
        case landscapeRight
    }

    /// Quarter turns matching Galaxy's Display.getRotation() wire convention:
    /// 0 upright, 1 device turned 90 degrees counterclockwise (bottom edge on right;
    /// UIInterfaceOrientation.landscapeRight), 2 upside-down, 3 device turned 90 degrees
    /// clockwise (bottom edge on left; UIInterfaceOrientation.landscapeLeft).
    static func virtualDesktopTurn(for orientation: InterfaceOrientation) -> Int {
        switch orientation {
        case .portrait: return 0
        case .landscapeRight: return 1
        case .portraitUpsideDown: return 2
        case .landscapeLeft: return 3
        case .unknown: return 0
        }
    }

    /// Quarter turns for one stream client's own window scene. Uses that client's attached scene;
    /// falls back to the sole connected scene only when there is one window, never borrowing
    /// another active window's orientation.
    static func virtualDesktopTurn(owningSceneOrientation: InterfaceOrientation?,
                                   connectedSceneOrientations: [InterfaceOrientation]) -> Int {
        if let own = owningSceneOrientation { return virtualDesktopTurn(for: own) }
        guard connectedSceneOrientations.count == 1, let sole = connectedSceneOrientations.first else {
            return 0
        }
        return virtualDesktopTurn(for: sole)
    }

    /// The share card, its message, and Close. A message taller than the card scrolls; Close stays inside.
    struct ShareCardBox: Equatable {
        var frame: CGRect
        var message: CGRect
        var close: CGRect
        var messageScrolls: Bool
    }

    static func shareCardBox(bounds: CGRect, top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat,
                              division: CGRect?, card: CGSize, message: CGFloat, close: CGFloat,
                              closeWidth: CGFloat? = nil,
                              margin: CGFloat, padding: CGFloat, spacing: CGFloat) -> ShareCardBox {
        let frame = shareCard(bounds: bounds, top: top, left: left, bottom: bottom, right: right,
                              division: division, card: card, margin: margin)
        let pad = max(0, padding)
        let inner = frame.insetBy(dx: pad, dy: pad)
        let innerWidth = max(0, inner.width)
        let closeHeight = min(max(0, close), max(0, inner.height))
        let gapUsed = message > 0 && closeHeight > 0 ? min(max(0, spacing), max(0, inner.height - closeHeight)) : 0
        let room = max(0, inner.height - closeHeight - gapUsed)
        let visible = min(max(0, message), room)
        let messageRect = CGRect(x: inner.minX, y: inner.minY, width: innerWidth, height: visible)
        let actionWidth = min(max(0, closeWidth ?? innerWidth), innerWidth)
        let closeRect = CGRect(x: inner.midX - actionWidth / 2, y: inner.maxY - closeHeight,
                               width: actionWidth, height: closeHeight)
        return ShareCardBox(frame: frame, message: messageRect, close: closeRect, messageScrolls: message > visible + 0.5)
    }
}
