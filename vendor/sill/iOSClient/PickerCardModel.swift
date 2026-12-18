import CoreGraphics
import Foundation

/// Card grid for the Apple window picker. Spacing and type follow the measured
/// Porthole control capsule (open bar 1156×112 px, tucked handle 154×64 px, on a
/// 1668×2420 portrait iPad): 16 pt page inset, 12 pt gap, 15 pt title, 12 pt subtitle.
/// The card radius is the card form of that chrome. The grid reloads about every 4 seconds
/// while it is on screen.
/// UI design reference: Porthole by iamngoni (github.com/alexfoxtm/porthole).
enum PickerCardMetrics {
    static let refreshInterval: TimeInterval = 4
    static let pageInset: CGFloat = 16
    static let gridGap: CGFloat = 12
    static let cardRadius: CGFloat = 16
    static let titlePointSize: CGFloat = 15
    static let subtitlePointSize: CGFloat = 12
    static let sectionPointSize: CGFloat = 13
    /// Host picker JPEGs are fitted to 160×104. A larger shot is still shown, up to this long side.
    static let thumbnailAspect: CGFloat = 160.0 / 104.0
    static let thumbnailLongSide: CGFloat = 720
    /// Clears the floating session pill when the grid is inline.
    static let inlineHeaderClearance: CGFloat = 64

    /// Window cards. An iPad landscape pane (about 1000 pt) is five across, not three.
    static func columns(for width: CGFloat) -> Int {
        if width >= 1200 { return 6 }
        if width >= 980 { return 5 }
        if width >= 740 { return 4 }
        if width >= 520 { return 3 }
        if width >= 340 { return 2 }
        return 1
    }

    /// Compact rows. Wide panes get more than one column; a phone stays a single list.
    static func rowColumns(for width: CGFloat) -> Int {
        if width >= 980 { return 3 }
        if width >= 740 { return 2 }
        return 1
    }

    /// The one page a single-column picker keeps to when a fold is in the way.
    /// Open flat and the cover have no band, so they keep the full width. The book pose
    /// uses one of its two pages, and the laptop pose the lower page (or the upper one
    /// when the keyboard crowds it), exactly as `DuoPosture.pickerLevels` places them.
    static func page(in bounds: CGRect, fold: FoldInfo, levels: DuoPosture.PickerLevels) -> CGRect {
        guard fold.band != nil else { return bounds }
        switch levels {
        case .stack(let page):
            return page
        case .beside(let list, let detail):
            return list.width * list.height >= detail.width * detail.height ? list : detail
        }
    }

    /// A reload is due only while the grid is visible and the scene is active.
    static func shouldRefresh(visible: Bool, sceneActive: Bool, now: Date, last: Date?) -> Bool {
        guard visible, sceneActive else { return false }
        guard let last else { return true }
        return now.timeIntervalSince(last) + 0.05 >= refreshInterval
    }
}

enum PickerCardSegment: String, Equatable {
    case windows
    case apps
}

enum PickerCardStyle: Equatable {
    case windowCard
    case compactRow
}

enum PickerCardMarker: String, Equatable {
    case hidden = "Hidden"
    case minimized = "Minimized"
}

struct PickerCardItem: Equatable, Identifiable {
    var id: String
    var app: String
    var title: String
    var kind: String?
    var detail: String?
    var bundleID: String?
    var appID: String?
    var iconPNG: String?
    var virtualDesktop: Int?
    /// Windows of this app collapsed into one Apps row. Zero for a reopen or installed row.
    var windowCount: Int = 0

    /// Stable across a refreshed offer. Choice ids and per-offer app ids change every list.
    /// The app name stays, so Claude and Claude (2) do not share a key.
    var imageKey: String {
        [app, title, kind ?? "", detail ?? "", bundleID ?? ""].joined(separator: "\n")
    }

    var isWindow: Bool { kind == "window" }

    var isInstalled: Bool { kind == "installed" }
}

struct PickerCardSection: Equatable, Identifiable {
    enum Kind: String, Equatable { case windows, openNow, allApps }
    var kind: Kind
    var title: String
    var items: [PickerCardItem]
    var id: Kind { kind }
}

enum PickerCardBoard {
    static let windowsLabel = "Windows"
    static let appsLabel = "Apps"
    static let openNowTitle = "Open now"
    static let allAppsTitle = "All apps"
    static let refreshLabel = "Refresh"
    static let closeWindowLabel = "Close Window"
    static let quitAppLabel = "Quit App"
    static let emptyWindowsTitle = "No windows to show"
    static let emptyWindowsDetail = "Allow Screen Recording for AppShare on the Mac, then tap Refresh."
    static let emptyOpenNow = "Nothing is open right now."
    static let emptyAppsTitle = "No apps to show"

    static func sections(segment: PickerCardSegment, running: [PickerCardItem], installed: [PickerCardItem]) -> [PickerCardSection] {
        switch segment {
        case .windows:
            return [PickerCardSection(kind: .windows, title: windowsLabel, items: running.filter(\.isWindow))]
        case .apps:
            return [
                PickerCardSection(kind: .openNow, title: openNowTitle, items: groupedApps(running.filter { !$0.isInstalled })),
                PickerCardSection(kind: .allApps, title: allAppsTitle, items: groupedApps(installed)),
            ]
        }
    }

    /// One row per app. A reopen-last row stays beside a running copy of the same app.
    /// `windowCount` is how many window rows collapsed into that app.
    static func groupedApps(_ items: [PickerCardItem]) -> [PickerCardItem] {
        var order: [String] = []
        var buckets: [String: [PickerCardItem]] = [:]
        for item in items {
            let key = groupKey(item)
            if buckets[key] == nil { order.append(key) }
            buckets[key, default: []].append(item)
        }
        let rows: [PickerCardItem] = order.compactMap { key in
            guard var row = buckets[key]?.first else { return nil }
            let group = buckets[key] ?? []
            row.windowCount = group.filter(\.isWindow).count
            if row.iconPNG == nil {
                row.iconPNG = group.lazy.compactMap(\.iconPNG).first
            }
            return row
        }
        return rows.sorted {
            let order = $0.app.localizedStandardCompare($1.app)
            if order == .orderedSame { return $0.id < $1.id }
            return order == .orderedAscending
        }
    }

    /// Windows with a thumbnail are cards. Apps, and a window the preview path did not fill, are rows.
    static func placement(segment: PickerCardSegment, isWindow: Bool, hasThumbnail: Bool) -> PickerCardStyle {
        if segment == .windows, isWindow, hasThumbnail { return .windowCard }
        return .compactRow
    }

    /// The picture keys that name exactly one item. A key shared by two windows of
    /// one app with one title must not carry either window's picture into the other.
    static func uniqueImageKeys(_ items: [PickerCardItem]) -> Set<String> {
        var counts: [String: Int] = [:]
        for item in items { counts[item.imageKey, default: 0] += 1 }
        return Set(counts.filter { $0.value == 1 }.keys)
    }

    /// The choice a retry opens after a reload. A picture key can name more than one
    /// window, so the tapped rank among its equals is kept while that key is still
    /// there; otherwise the first choice with the key.
    static func retryIndex(_ items: [PickerCardItem], key: String, rank: Int?) -> Int? {
        let same = items.indices.filter { items[$0].imageKey == key }
        if let rank, same.indices.contains(rank) { return same[rank] }
        return same.first
    }

    static func marker(detail: String?) -> PickerCardMarker? {
        switch detail {
        case "Minimized": return .minimized
        case "Off-screen", "Hidden": return .hidden
        default: return nil
        }
    }

    static func rowTitle(_ item: PickerCardItem, segment: PickerCardSegment) -> String {
        if segment == .apps || !item.isWindow {
            let name = item.app.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? "Mac App" : name
        }
        let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? "Untitled Window" : title
    }

    static func rowDetail(_ item: PickerCardItem, segment: PickerCardSegment) -> String {
        if segment == .apps {
            if item.kind == "reopen" || item.kind == "installed" {
                if let detail = item.detail, !detail.isEmpty { return detail }
                return item.kind == "reopen" ? "Closed · Open & share" : "Open & share"
            }
            if item.windowCount > 0 {
                return item.windowCount == 1 ? "1 window" : "\(item.windowCount) windows"
            }
            if let detail = item.detail, !detail.isEmpty { return detail }
            return ""
        }
        var parts = [item.app]
        if item.virtualDesktop == 1 { parts.append("Virtual Desktop") }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private static func groupKey(_ item: PickerCardItem) -> String {
        if item.kind == "reopen" { return "reopen:\(item.bundleID ?? item.app)" }
        return item.appID ?? item.bundleID ?? item.app
    }
}
