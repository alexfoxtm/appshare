import CoreGraphics
import Foundation

/// Card grid for the Apple window picker. Spacing and type follow the measured
/// Porthole control capsule (open bar 1156×112 px, tucked handle 154×64 px, on a
/// 1668×2420 portrait iPad): 16 pt page inset, 12 pt gap, 15 pt title, 12 pt subtitle.
/// The card radius is the card form of that chrome. The grid reloads about every 4 seconds
/// while it is on screen.
enum PickerCardMetrics {
    static let refreshInterval: TimeInterval = 4
    static let pageInset: CGFloat = 16
    static let gridGap: CGFloat = 12
    static let cardRadius: CGFloat = 16
    static let titlePointSize: CGFloat = 15
    static let subtitlePointSize: CGFloat = 12
    static let sectionPointSize: CGFloat = 13
    /// Host picker JPEGs are fitted to 160×104.
    static let thumbnailAspect: CGFloat = 160.0 / 104.0
    /// Clears the floating session pill when the grid is inline.
    static let inlineHeaderClearance: CGFloat = 64

    static func columns(for width: CGFloat) -> Int {
        if width >= 900 { return 3 }
        if width >= 340 { return 2 }
        return 1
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

    /// Stable across a refreshed offer. Choice ids change every list; the picture does not.
    var imageKey: String {
        [app, title, kind ?? "", detail ?? "", bundleID ?? "", appID ?? ""].joined(separator: "\n")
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
    static func groupedApps(_ items: [PickerCardItem]) -> [PickerCardItem] {
        var seen: Set<String> = []
        var rows: [PickerCardItem] = []
        for item in items where seen.insert(groupKey(item)).inserted {
            rows.append(item)
        }
        return rows.sorted {
            let order = $0.app.localizedStandardCompare($1.app)
            if order == .orderedSame { return $0.id < $1.id }
            return order == .orderedAscending
        }
    }

    private static func groupKey(_ item: PickerCardItem) -> String {
        if item.kind == "reopen" { return "reopen:\(item.bundleID ?? item.app)" }
        return item.appID ?? item.bundleID ?? item.app
    }
}
