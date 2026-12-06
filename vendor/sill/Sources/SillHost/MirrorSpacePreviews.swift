import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Where each window sits on a desktop card, and when that card's picture may be sent.
///
/// Window frames and the display bounds use the host's top-left screen coordinates, the same
/// space as `WindowSizer.liveBounds` and Accessibility. The card bitmap's origin is bottom-left,
/// so a window near the top of the display is drawn near the top of the card.
/// `order` is front to back: a smaller order is closer to the person and is drawn later.
enum MirrorSpacePreviews {
    static let card = CGSize(width: 208, height: 132)
    static let windowCap = 12
    static let refreshInterval: TimeInterval = 10
    /// A Space with nothing to draw. Wallpaper of an inactive Space was not shown to be capturable.
    static let emptyFill = (red: UInt8(44), green: UInt8(44), blue: UInt8(46))

    struct Window: Equatable {
        var frame: CGRect
        var minimized: Bool
        var order: Int
    }

    struct Placement: Equatable {
        var index: Int
        var destination: CGRect
        var order: Int
    }

    struct Desk: Equatable {
        var display: String
        var space: String
        var streamed: Bool
    }

    struct Decision: Equatable {
        var flagged: Bool
        var holdsGrant: Bool
        var locked: Bool
        var switching: Bool
        /// Nil the first time this Space is considered.
        var secondsSinceRefresh: TimeInterval?
        var bytesChanged: Bool
    }

    struct Fit {
        var scale: CGFloat
        var offset: CGPoint
        var fitted: CGSize

        static func make(display: CGRect, card: CGSize) -> Fit? {
            guard display.width > 0, display.height > 0, card.width > 0, card.height > 0,
                  display.origin.x.isFinite, display.origin.y.isFinite,
                  display.width.isFinite, display.height.isFinite,
                  card.width.isFinite, card.height.isFinite else { return nil }
            let scale = min(card.width / display.width, card.height / display.height)
            guard scale.isFinite, scale > 0 else { return nil }
            let fitted = CGSize(width: display.width * scale, height: display.height * scale)
            return Fit(scale: scale, offset: CGPoint(x: (card.width - fitted.width) / 2, y: (card.height - fitted.height) / 2),
                       fitted: fitted)
        }

        func cardRect(_ global: CGRect, display: CGRect) -> CGRect {
            let height = global.height * scale
            return CGRect(x: offset.x + (global.minX - display.minX) * scale,
                          y: offset.y + fitted.height - (global.minY - display.minY) * scale - height,
                          width: global.width * scale, height: height)
        }
    }

    /// The front `windowCap` windows that meet the display, minimized ones left out.
    /// The result is back to front, which is the order to draw.
    static func layout(windows: [Window], display: CGRect, card: CGSize) -> [Placement] {
        guard let fit = Fit.make(display: display, card: card) else { return [] }
        var kept: [Placement] = []
        for (index, window) in windows.enumerated() {
            guard !window.minimized, usable(window.frame) else { continue }
            let visible = window.frame.intersection(display)
            guard usable(visible) else { continue }
            kept.append(Placement(index: index, destination: fit.cardRect(visible, display: display), order: window.order))
        }
        kept.sort { $0.order == $1.order ? $0.index < $1.index : $0.order < $1.order }
        if kept.count > windowCap { kept.removeLast(kept.count - windowCap) }
        kept.sort { $0.order == $1.order ? $0.index > $1.index : $0.order > $1.order }
        return kept
    }

    /// Draw `images` over `background` (or the plain fill) in `layout`'s order.
    /// A window that crosses the display is clipped to it; it is not squeezed into the visible part.
    static func compose(images: [CGImage?], windows: [Window], display: CGRect, card: CGSize,
                        background: CGImage? = nil) -> CGImage? {
        let width = Int(card.width.rounded())
        let height = Int(card.height.rounded())
        guard width > 0, height > 0, let fit = Fit.make(display: display, card: card),
              let context = bitmap(width: width, height: height) else { return nil }
        fill(context, size: CGSize(width: width, height: height), color: emptyFill)
        context.interpolationQuality = .none
        if let background {
            context.draw(background, in: CGRect(origin: fit.offset, size: fit.fitted))
        }
        for placement in layout(windows: windows, display: display, card: card) {
            guard windows.indices.contains(placement.index), images.indices.contains(placement.index),
                  let image = images[placement.index] else { continue }
            let window = windows[placement.index]
            context.saveGState()
            context.clip(to: placement.destination)
            context.draw(image, in: fit.cardRect(window.frame, display: display))
            context.restoreGState()
        }
        return context.makeImage()
    }

    static func solid(size: CGSize, red: UInt8, green: UInt8, blue: UInt8) -> CGImage? {
        let width = Int(size.width.rounded())
        let height = Int(size.height.rounded())
        guard width > 0, height > 0, size.width.isFinite, size.height.isFinite,
              let context = bitmap(width: width, height: height) else { return nil }
        fill(context, size: CGSize(width: width, height: height), color: (red, green, blue))
        return context.makeImage()
    }

    static func jpegData(_ image: CGImage, maxBytes: Int) -> Data? {
        guard maxBytes >= 4 else { return nil }
        for quality in [0.6, 0.4, 0.2, 0.1] as [CGFloat] {
            guard let data = encodeJPEG(image, quality: quality), data.count <= maxBytes,
                  data.starts(with: [0xff, 0xd8]) else { continue }
            return data
        }
        return nil
    }

    static func shouldSend(_ decision: Decision, interval: TimeInterval = refreshInterval) -> Bool {
        guard decision.flagged, decision.holdsGrant, !decision.locked, !decision.switching,
              decision.bytesChanged, interval.isFinite, interval >= 0 else { return false }
        guard let elapsed = decision.secondsSinceRefresh else { return true }
        return elapsed.isFinite && elapsed >= interval
    }

    /// Spaces worth capturing now. Bytes are treated as changed: the caller compares them after composing.
    static func due(desks: [Desk], store: Store, now: TimeInterval, decision: Decision) -> [String] {
        var seen = Set<String>()
        var keys: [String] = []
        for desk in desks where !desk.streamed {
            let key = Store.key(display: desk.display, space: desk.space)
            guard seen.insert(key).inserted else { continue }
            var item = decision
            item.secondsSinceRefresh = store.secondsSince(key, now: now)
            item.bytesChanged = true
            if shouldSend(item) { keys.append(key) }
        }
        return keys
    }

    /// Order due Spaces for a capture pass: never-attempted Spaces first, then least recently
    /// attempted Spaces, breaking ties by catalog order.
    static func orderDue(_ keys: [String], store: Store) -> [String] {
        keys.enumerated().sorted { left, right in
            switch (store.lastAttempt(left.element), store.lastAttempt(right.element)) {
            case (nil, nil):
                return left.offset < right.offset
            case (nil, .some):
                return true
            case (.some, nil):
                return false
            case (.some(let a), .some(let b)):
                return a == b ? left.offset < right.offset : a < b
            }
        }.map(\.element)
    }

    struct Store {
        private var pictures: [String: Data] = [:]
        private var refreshed: [String: TimeInterval] = [:]
        private var attempts: [String: UInt64] = [:]
        private var nextAttempt: UInt64 = 0

        static func key(display: String, space: String) -> String { display + ":" + space }

        mutating func reset() {
            pictures.removeAll()
            refreshed.removeAll()
            attempts.removeAll()
            nextAttempt = 0
        }

        mutating func retain(_ keys: Set<String>) {
            pictures = pictures.filter { keys.contains($0.key) }
            refreshed = refreshed.filter { keys.contains($0.key) }
            attempts = attempts.filter { keys.contains($0.key) }
        }

        func picture(_ key: String) -> Data? { pictures[key] }

        func changed(_ key: String, bytes: Data) -> Bool { pictures[key] != bytes }

        mutating func store(_ key: String, bytes: Data, at time: TimeInterval) {
            pictures[key] = bytes
            refreshed[key] = time
            recordAttempt(key)
        }

        mutating func touch(_ key: String, at time: TimeInterval) {
            refreshed[key] = time
            recordAttempt(key)
        }

        func secondsSince(_ key: String, now: TimeInterval) -> TimeInterval? {
            guard let at = refreshed[key] else { return nil }
            guard now.isFinite, at.isFinite else { return .nan }
            return now - at
        }

        func lastAttempt(_ key: String) -> UInt64? {
            attempts[key]
        }

        /// Drop the JPEGs sent to one viewer and keep each Space's refresh time and attempt order.
        mutating func forgetSent() {
            pictures.removeAll()
        }

        private mutating func recordAttempt(_ key: String) {
            nextAttempt += 1
            attempts[key] = nextAttempt
        }
    }

    struct WindowMark: Equatable {
        var pid: Int32
        var windowID: UInt32
    }

    /// Pictures are composed only for the display the live grant covers.
    /// The send path uses the same rule: `ScopedPublication.allows` calls `admitsPreview`.
    static func admits(pictureDisplay: String, grantDisplay: String?) -> Bool {
        ScopedPublication.admitsPreview(pictureDisplay: pictureDisplay, grantDisplay: grantDisplay)
    }

    /// Spaces on the granted display. Other displays stay in the catalog and are not composed.
    static func desksToPicture(_ desks: [Desk], grantDisplay: String?) -> [Desk] {
        desks.filter { admits(pictureDisplay: $0.display, grantDisplay: grantDisplay) }
    }

    /// The time a Space's picture was produced. The refresh interval is measured from this, not from
    /// the start of the pass.
    static func refreshStamp(produced: TimeInterval, passStarted: TimeInterval) -> TimeInterval {
        _ = passStarted
        return produced
    }

    /// A minimized window hides only the window with the same pid and window id. The frame is not an input.
    /// A zero pid or window id is not an identity.
    static func hides(pid: Int32, windowID: UInt32, marks: [WindowMark]) -> Bool {
        guard pid != 0, windowID != 0 else { return false }
        return marks.contains { $0.pid == pid && $0.windowID == windowID }
    }

    /// Active-display counts that can still picture a valid catalog. MirrorSpaces accepts 64.
    static func composes(activeDisplays: UInt32) -> Bool {
        (1...64).contains(activeDisplays)
    }

    /// Whether a Mirror grant admits a window owned by `pid`, evaluated when capture or input happens.
    /// When Mirror excludes only the host process (`includedApplications == nil`), every other app is admitted.
    /// When Mirror fell back to a fixed list of peer apps, only a still-running app whose launch date matches
    /// the snapshot taken at Mirror start is admitted; an app launched later, a recycled pid, or a window
    /// without an owning process is refused.
    static func admitsWindow(pid: pid_t?, ownPID: pid_t, includedApplications: [pid_t: Date]?,
                             runningLaunchDate: (pid_t) -> Date?) -> Bool {
        guard pid != ownPID else { return false }
        guard let includedApplications else { return true }
        guard let pid, let launched = includedApplications[pid],
              let current = runningLaunchDate(pid) else { return false }
        return current == launched
    }

    /// One capture pass. Cancel retires the token. The slot stays taken until the pass returns.
    struct Pass {
        private var occupied = false
        private var generation = 0

        struct Token: Equatable {
            fileprivate var generation: Int
        }

        mutating func start() -> Token? {
            guard !occupied else { return nil }
            occupied = true
            generation += 1
            return Token(generation: generation)
        }

        /// Retire the in-flight token. The slot stays taken until `finish`.
        mutating func cancel() {
            generation += 1
        }

        func current(_ token: Token) -> Bool {
            occupied && token.generation == generation
        }

        mutating func finish() {
            occupied = false
        }

        var inFlight: Bool { occupied }
    }

    /// One screenshot of a pass. The thumbnail path bounds a capture with `captureThumbnail`.
    /// The first shot that does not return records that Space's attempt and ends the pass, so a hang
    /// does not wait once per window or starve other due Spaces.
    /// A result that arrives after the pass ended is discarded and cannot be stored.
    enum ShotBudget {
        static let timeout: TimeInterval = 2

        enum Decision: Equatable {
            case keep
            case blank
            case endPass
            case discard
        }

        static func decide(returned: Bool, passCurrent: Bool, hasImage: Bool) -> Decision {
            guard passCurrent else { return .discard }
            guard returned else { return .endPass }
            return hasImage ? .keep : .blank
        }
    }

    private static func usable(_ rect: CGRect) -> Bool {
        rect.origin.x.isFinite && rect.origin.y.isFinite && rect.width.isFinite && rect.height.isFinite
            && !rect.isNull && !rect.isEmpty && rect.width > 0 && rect.height > 0
    }

    private static func bitmap(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
    }

    private static func fill(_ context: CGContext, size: CGSize, color: (red: UInt8, green: UInt8, blue: UInt8)) {
        guard let fill = CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(),
                                 components: [CGFloat(color.red) / 255, CGFloat(color.green) / 255,
                                              CGFloat(color.blue) / 255, 1]) else { return }
        context.setFillColor(fill)
        context.fill(CGRect(origin: .zero, size: size))
    }

    private static func encodeJPEG(_ image: CGImage, quality: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
}
