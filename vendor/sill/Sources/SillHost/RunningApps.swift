import Foundation

/// The Running list's app rows, pure so the check can drive it.
///
/// A running app is listed when it is regular (or the scoped owner of a live share), is not this
/// process, and is not a service: an accessory helper of a listed regular app, an XPC panel service,
/// or the virtual machine service. A regular app stays listed even when its bundle id extends
/// another's. An app with no process identifier (Claude Desktop reports pid -1) is still listed:
/// it is identified by bundle id, and the windows of a helper whose bundle id extends its bundle id
/// are choices of that row, not a row of their own. Each of those windows keeps the helper's process
/// id, launch, and bundle, so a pick can match the window's owner. The row the device sees is still
/// the regular app.
package enum RunningApps {
    /// One running app, in the plain values the catalog judges it by.
    package struct App {
        /// The process identifier, or -1 when the app has none. 0 is not that case.
        package let pid: Int32
        package let bundleID: String
        package let name: String
        package let isRegular: Bool
        package let isHidden: Bool
        package let isScopedOwner: Bool
        /// The launch identity for a pid > 0 app; nil for a pid -1 app, which has no process.
        package let launched: WindowOwnerLaunch?
        package init(pid: Int32, bundleID: String, name: String, isRegular: Bool, isHidden: Bool,
                     isScopedOwner: Bool, launched: WindowOwnerLaunch?) {
            self.pid = pid; self.bundleID = bundleID; self.name = name; self.isRegular = isRegular
            self.isHidden = isHidden; self.isScopedOwner = isScopedOwner; self.launched = launched
        }
    }

    /// One window as the catalog lists it.
    package struct Window {
        package let windowID: UInt32
        package let pid: Int32
        package let bundleID: String?
        package let appName: String?
        package let title: String?
        package let isOnScreen: Bool
        package let intersectsDisplay: Bool
        /// The owning process's launch, when the catalog has already read it. A folded helper uses this
        /// so the choice is not stamped with the parent app's launch.
        package let launched: WindowOwnerLaunch?
        package init(windowID: UInt32, pid: Int32, bundleID: String?, appName: String?,
                     title: String?, isOnScreen: Bool, launched: WindowOwnerLaunch? = nil,
                     intersectsDisplay: Bool = false) {
            self.windowID = windowID; self.pid = pid; self.bundleID = bundleID
            self.appName = appName; self.title = title; self.isOnScreen = isOnScreen
            self.launched = launched
            self.intersectsDisplay = intersectsDisplay
        }
    }

    /// Services that are not apps: the open and save panel service and the virtual machine service.
    package static func isService(bundleID: String) -> Bool {
        let id = bundleID.lowercased()
        return id.hasPrefix("com.apple.appkit.xpc.") || id == "com.apple.virtualization.virtualmachine"
    }

    /// True when `bundleID` is a helper of `parent`: it extends that bundle id (`parent` + ".").
    package static func extends(_ bundleID: String, parent: String) -> Bool {
        let id = bundleID.lowercased()
        let base = parent.lowercased()
        return !base.isEmpty && id != base && id.hasPrefix(base + ".")
    }

    /// The apps that are listed: regular (or the scoped owner of a live share), not this process,
    /// not this app, not a service, and not an accessory helper of a listed regular app.
    ///
    /// A pid greater than 0 stays even with an empty bundle id. Only pid -1 needs a bundle id, and
    /// only one such entry per bundle. It is dropped when a live pid greater than 0 already has that
    /// bundle. pid 0 is not an app with no process id.
    package static func listed(apps: [App], ownPID: Int32, ownBundleID: String? = nil) -> [App] {
        let eligible = apps.filter { app in
            guard app.pid != ownPID, !isService(bundleID: app.bundleID) else { return false }
            if app.pid == -1 {
                guard !app.bundleID.isEmpty else { return false }
            } else if app.pid <= 0 {
                return false
            }
            if let ownBundleID, !app.bundleID.isEmpty,
               app.bundleID.lowercased() == ownBundleID.lowercased() { return false }
            return app.isRegular || app.isScopedOwner
        }
        let regularIDs = Set(eligible.filter(\.isRegular).map(\.bundleID))
        let kept = eligible.filter { app in
            if app.isRegular { return true }
            return !regularIDs.contains { extends(app.bundleID, parent: $0) }
        }
        let liveBundles = Set(kept.filter { $0.pid > 0 && !$0.bundleID.isEmpty }.map { $0.bundleID.lowercased() })
        var seenNoPID: Set<String> = []
        return kept.filter { app in
            guard app.pid == -1 else { return true }
            let key = app.bundleID.lowercased()
            if liveBundles.contains(key) { return false }
            return seenNoPID.insert(key).inserted
        }
    }

    /// The listed app a window belongs to: the longest listed bundle id the window's bundle equals
    /// or extends. A helper follows its app. Another regular app whose bundle is longer stays itself.
    /// A service belongs to nobody.
    package static func ownerBundle(of window: Window, listed: [App]) -> String? {
        guard let raw = window.bundleID, !raw.isEmpty, !isService(bundleID: raw) else { return nil }
        let id = raw.lowercased()
        let matches = listed.filter { app in
            let base = app.bundleID.lowercased()
            // The same empty-base guard as extends: "" + "." is ".", which would match every
            // bundle that starts with a dot.
            return !base.isEmpty && (id == base || id.hasPrefix(base + "."))
        }
        return matches.max(by: { $0.bundleID.count < $1.bundleID.count })?.bundleID
    }

    /// The windows folded into `app`. An ordinary app with a positive pid gets only that process's
    /// own-bundle windows. A helper whose bundle extends the app's is a choice of that app (the
    /// longest match), including when the app itself has no process id. A second copy of the same
    /// bundle does not take the helper.
    package static func windows(for app: App, in windows: [Window], listed: [App]) -> [Window] {
        let key = app.bundleID.lowercased()
        let siblings = listed.filter { $0.bundleID.lowercased() == key }
        return windows.filter { window in
            if let owner = ownerBundle(of: window, listed: listed) {
                guard owner.lowercased() == key else { return false }
                if window.pid == app.pid { return true }
                let helper = window.bundleID.map { extends($0, parent: app.bundleID) } ?? false
                guard helper || app.pid <= 0 else { return false }
                return siblings.count == 1
            }
            return app.pid > 0 && window.pid == app.pid
        }
    }

    /// The process a window choice is picked as. A window of the app itself uses the app. A folded
    /// helper keeps its own pid, launch, and bundle. The choice's row bundle stays the app's.
    private struct ChoiceIdentity {
        var pid: Int32
        var launched: WindowOwnerLaunch
        var bundleID: String
        var ownerBundleID: String?
        var folded: Bool
    }

    private static func choiceIdentity(app: App, window: Window, apps: [App]) -> ChoiceIdentity? {
        let folded = window.pid != app.pid
        if !folded {
            let launched = app.launched ?? .launchServices(Date(timeIntervalSince1970: 0))
            return .init(pid: app.pid, launched: launched, bundleID: window.bundleID ?? app.bundleID,
                         ownerBundleID: nil, folded: false)
        }
        guard window.pid > 0 else { return nil }
        let owner = apps.first { $0.pid == window.pid && $0.pid > 0 }
        guard let launched = window.launched ?? owner?.launched else { return nil }
        guard let ownerBundle = window.bundleID ?? owner?.bundleID, !ownerBundle.isEmpty else { return nil }
        return .init(pid: window.pid, launched: launched, bundleID: app.bundleID,
                     ownerBundleID: ownerBundle, folded: true)
    }

    /// The rows for one snapshot: exact on-screen, minimized and off-screen choices, or the app row when there
    /// is none. `windowStates` proves which non-empty titles belong to live standard windows. A shared title
    /// is still offered: off-screen rows are minimized when every standard window with that title that is not
    /// already on screen is minimized, and on another Space when none of them is minimized. A title that is
    /// both minimized and on another Space is left out, because a pick can confirm only one of those states
    /// and would otherwise unminimize the wrong window. An empty result leaves unverified surfaces out.
    /// Nil means the process's launch identity no longer matches, and that app is left out.
    /// Off-screen helpers and windows stranded on a detached display are excluded. Untitled windows stay out.
    /// A titled off-screen window without an Accessibility answer is still listed as off-screen.
    package static func sources(apps: [App], windows: [Window], ownPID: Int32, ownBundleID: String? = nil,
                                windowStates: (App) -> [String: Bool]? = { _ in [:] }) -> [WindowPickerBroker.Source] {
        let rows = listed(apps: apps, ownPID: ownPID, ownBundleID: ownBundleID)
        var out: [WindowPickerBroker.Source] = []
        for app in rows {
            let launched = app.launched ?? .launchServices(Date(timeIntervalSince1970: 0))
            var choices: [WindowPickerBroker.Source] = []
            if !app.isHidden {
                let mine = Self.windows(for: app, in: windows, listed: rows)
                choices = mine.filter(\.isOnScreen).compactMap { window in
                    guard let identity = choiceIdentity(app: app, window: window, apps: apps) else { return nil }
                    return .init(windowID: window.windowID, pid: identity.pid, launched: identity.launched,
                                 app: identity.folded ? app.name : (window.appName ?? app.name),
                                 title: window.title ?? "",
                                 bundleID: identity.bundleID, ownerBundleID: identity.ownerBundleID)
                }
                if WindowPickerBroker.Source.Kind.minimized.allowsOwner(isRegular: app.isRegular) {
                    let offScreen = mine.filter {
                        !$0.isOnScreen && !($0.title ?? "").isEmpty && $0.pid == app.pid && app.pid > 0
                    }
                    let states: [String: Bool]
                    if offScreen.isEmpty {
                        states = [:]
                    } else if let found = windowStates(app) {
                        states = found
                    } else {
                        continue
                    }
                    let owned = mine.filter { $0.pid == app.pid }
                    let onScreenCounts = Dictionary(grouping: owned.filter(\.isOnScreen), by: { $0.title ?? "" })
                    let offScreenCounts = Dictionary(grouping: offScreen, by: { $0.title ?? "" })
                    for window in offScreen {
                        guard let title = window.title, !title.isEmpty,
                              let kind = offScreenKind(title: title, intersectsDisplay: window.intersectsDisplay,
                                                       states: states,
                                                       onScreen: onScreenCounts[title]?.count ?? 0,
                                                       offScreen: offScreenCounts[title]?.count ?? 0) else { continue }
                        choices.append(.init(windowID: window.windowID, pid: app.pid, launched: launched,
                                             app: window.appName ?? app.name, title: title,
                                             bundleID: window.bundleID ?? app.bundleID,
                                             kind: kind))
                    }
                }
            }
            let appChoice = WindowPickerBroker.Source.Kind.app(hidden: app.isHidden)
            if choices.isEmpty, appChoice.allowsOwner(isRegular: app.isRegular) {
                choices.append(.init(windowID: 0, pid: app.pid, launched: launched, app: app.name, title: "",
                                     bundleID: app.bundleID, kind: appChoice))
            }
            out.append(contentsOf: choices)
        }
        return out
    }

    /// The kind of one titled off-screen row, or nil when Accessibility proves it is not a live window.
    ///
    /// `states[title]` is the minimized flag. When Accessibility counts are present they override that flag:
    /// on-screen rows consume the not-minimized windows first, and the off-screen rows that remain are
    /// minimized only when nothing not-minimized is still unaccounted for. More off-screen rows than those
    /// windows is a retained surface sharing the title, so none of them is offered. A Boolean without counts
    /// is the flag the checks inject: true lists every off-screen row as minimized, false lists rows that
    /// meet a display as on another Space.
    ///
    /// No answer at all for the app (no Accessibility permission, or nothing standard of it): the window
    /// server still lists the titled window, so it is offered as off-screen rather than dropped. A pick can
    /// bring its app forward; without a title there is nothing to name or match it by.
    private static func offScreenKind(title: String, intersectsDisplay: Bool, states: [String: Bool],
                                      onScreen: Int, offScreen: Int) -> WindowPickerBroker.Source.Kind? {
        let minimizedCount: Int
        let openCount: Int
        if let counts = ScopedReveal.standardWindowCounts(states, title: title) {
            minimizedCount = counts.minimized
            openCount = counts.open
        } else if states[title] == true {
            minimizedCount = offScreen
            openCount = 0
        } else if states[title] == false {
            minimizedCount = 0
            openCount = onScreen + offScreen
        } else if states.isEmpty {
            return intersectsDisplay ? .offscreen : nil
        } else {
            return nil
        }
        guard minimizedCount + openCount > 0, offScreen > 0 else { return nil }
        let otherSpace = max(0, openCount - onScreen)
        // A retained surface leaves more off-screen rows than Accessibility can account for.
        guard offScreen <= minimizedCount + otherSpace else { return nil }
        if minimizedCount > 0, otherSpace == 0 { return .minimized }
        if minimizedCount == 0, otherSpace > 0, intersectsDisplay { return .offscreen }
        return nil
    }
}
