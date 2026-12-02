import Foundation

/// The Running list's app rows, pure so the check can drive it.
///
/// A running app is listed when it is regular (or the scoped owner of a live share), is not this
/// process, and is not a service: an accessory helper of a listed regular app, an XPC panel service,
/// or the virtual machine service. A regular app stays listed even when its bundle id extends
/// another's. An app with no process identifier (Claude Desktop reports pid -1) is still listed:
/// it is identified by bundle id, and the windows of a helper whose bundle id extends its bundle id
/// are its choices, not a row of their own.
package enum RunningApps {
    /// One running app, in the plain values the catalog judges it by.
    package struct App {
        /// The process identifier, or -1 when the app has none.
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
        package init(windowID: UInt32, pid: Int32, bundleID: String?, appName: String?,
                     title: String?, isOnScreen: Bool) {
            self.windowID = windowID; self.pid = pid; self.bundleID = bundleID
            self.appName = appName; self.title = title; self.isOnScreen = isOnScreen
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
    package static func listed(apps: [App], ownPID: Int32, ownBundleID: String? = nil) -> [App] {
        let eligible = apps.filter { app in
            guard !app.bundleID.isEmpty, app.pid != ownPID, !isService(bundleID: app.bundleID) else { return false }
            if let ownBundleID, app.bundleID == ownBundleID { return false }
            return app.isRegular || app.isScopedOwner
        }
        let regularIDs = Set(eligible.filter(\.isRegular).map(\.bundleID))
        return eligible.filter { app in
            if app.isRegular { return true }
            return !regularIDs.contains { extends(app.bundleID, parent: $0) }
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
            return id == base || id.hasPrefix(base + ".")
        }
        return matches.max(by: { $0.bundleID.count < $1.bundleID.count })?.bundleID
    }

    /// The windows folded into `app`. An ordinary app gets its own process's windows. A helper's
    /// on-screen window, whose bundle id extends the app's, is a choice of that app (the longest
    /// match), including when the app itself has no process id. It is not a row of its own.
    package static func windows(for app: App, in windows: [Window], listed: [App]) -> [Window] {
        let siblings = listed.filter { $0.bundleID == app.bundleID }
        return windows.filter { window in
            if let owner = ownerBundle(of: window, listed: listed) {
                guard owner == app.bundleID else { return false }
                // The window's own process, or the one instance of this bundle (a pid -1 app, or a
                // helper process that is not another copy of the app).
                return window.pid == app.pid || siblings.count == 1
            }
            return app.pid > 0 && window.pid == app.pid
        }
    }

    /// The rows for one snapshot: the app's on-screen windows as choices, or the app row when there
    /// is none. `minimized` yields the app's minimized window titles (AX; empty for a pid -1 app).
    package static func sources(apps: [App], windows: [Window], ownPID: Int32, ownBundleID: String? = nil,
                                minimized: (App) -> Set<String> = { _ in [] }) -> [WindowPickerBroker.Source] {
        let rows = listed(apps: apps, ownPID: ownPID, ownBundleID: ownBundleID)
        var out: [WindowPickerBroker.Source] = []
        for app in rows {
            // A pid -1 app has no launch identity. Rows of one bundle share the sentinel;
            // `sameInstance` keeps a different bundle its own row.
            let launched = app.launched ?? .launchServices(Date(timeIntervalSince1970: 0))
            var choices: [WindowPickerBroker.Source] = []
            if !app.isHidden {
                let mine = Self.windows(for: app, in: windows, listed: rows)
                choices = mine.filter(\.isOnScreen).map { window in
                    let folded = window.pid != app.pid
                    return .init(windowID: window.windowID, pid: app.pid, launched: launched,
                                 app: folded ? app.name : (window.appName ?? app.name),
                                 title: window.title ?? "",
                                 bundleID: folded ? app.bundleID : (window.bundleID ?? app.bundleID))
                }
                if WindowPickerBroker.Source.Kind.minimized.allowsOwner(isRegular: app.isRegular) {
                    let offScreen = mine.filter { !$0.isOnScreen && !($0.title ?? "").isEmpty }
                    let titles = offScreen.isEmpty ? [] : minimized(app)
                    for title in titles.sorted() {
                        let matches = offScreen.filter { $0.title == title }
                        guard matches.count == 1, let window = matches.first else { continue }
                        let folded = window.pid != app.pid
                        choices.append(.init(windowID: window.windowID, pid: app.pid, launched: launched,
                                             app: folded ? app.name : (window.appName ?? app.name),
                                             title: title, bundleID: app.bundleID, kind: .minimized))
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
}
