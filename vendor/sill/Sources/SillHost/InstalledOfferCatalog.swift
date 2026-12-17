import Foundation

/// The installed apps one exact-chooser offer may name, each by an opaque id of the offer's own.
///
/// The phone never gets a bundle id, path, pid or window number: it is handed a fresh lowercase UUID
/// per row and sends only that back. An id means something in the catalog that made it, once, and
/// only while the bundle it named is still the same app on disk. Nothing here opens an app, starts a
/// stream, takes input or asks about a Space or a desktop; it only lists and resolves.
struct InstalledOfferCatalog {
    /// One installed app this offer may name.
    struct App: Equatable, Sendable {
        /// Opaque to the phone: a canonical lowercase UUID, never the zero UUID.
        let id: String
        /// The app's display name, as the Apps list finds it.
        let name: String
        let bundleID: String
        /// The bundle on disk, re-verified before an id resolves.
        let path: String
    }

    /// The rows, in InstalledApps' order (by display name).
    private(set) var apps: [App]
    private var byID: [String: App]
    /// Ids already resolved once: a repeated ask names nothing.
    private var spent: Set<String> = []

    private static let zeroID = "00000000-0000-0000-0000-000000000000"

    /// One offer's catalog from InstalledApps' list. `ownBundleID` and `ownBundlePath` are Sill
    /// itself, which is never a row; `makeID` is injectable so a check can force a repeated id.
    init(apps found: [InstalledApps.App],
         ownBundleID: String? = Bundle.main.bundleIdentifier,
         ownBundlePath: String? = Bundle.main.bundleURL.path,
         makeID: () -> String = { UUID().uuidString.lowercased() }) {
        var listed: [App] = []
        var rows: [String: App] = [:]
        var repeated: Set<String> = []
        for app in Self.userFacing(found, ownBundleID: ownBundleID, ownBundlePath: ownBundlePath) {
            let id = makeID().lowercased()
            guard Self.isOpaqueID(id), !repeated.contains(id) else { continue }
            guard rows[id] == nil else {
                // Two apps named by one id: neither can be picked, so the id names nothing.
                rows[id] = nil
                repeated.insert(id)
                continue
            }
            let row = App(id: id, name: app.name, bundleID: app.bundleID, path: app.path)
            rows[id] = row
            listed.append(row)
        }
        apps = listed.filter { !repeated.contains($0.id) }
        byID = rows
    }

    /// One offer's catalog from the applications folders themselves (InstalledApps.find).
    static func listing(in dirs: [String], reach: InstalledApps.Reach = InstalledApps.Reach(),
                        ownBundleID: String? = Bundle.main.bundleIdentifier,
                        ownBundlePath: String? = Bundle.main.bundleURL.path,
                        makeID: () -> String = { UUID().uuidString.lowercased() }) -> InstalledOfferCatalog {
        InstalledOfferCatalog(apps: InstalledApps.find(in: dirs, reach: reach),
                              ownBundleID: ownBundleID, ownBundlePath: ownBundlePath, makeID: makeID)
    }

    /// The app `id` names, or nil. Nil for an id another offer made (foreign), one already resolved
    /// here (repeated), or one whose bundle is gone, replaced or unreachable now (stale): the bundle
    /// is re-verified with InstalledApps.launchURL before it is answered. A nil answer changes
    /// nothing else, so a stale id may be tried again if its volume comes back.
    mutating func resolve(_ id: String) -> App? {
        guard let app = byID[id], !spent.contains(id),
              InstalledApps.launchURL(for: app.path, bundleID: app.bundleID) != nil else { return nil }
        spent.insert(id)
        return app
    }

    /// Whether `id` is a canonical lowercase UUID, never the zero one.
    static func isOpaqueID(_ id: String) -> Bool {
        id != zeroID && UUID(uuidString: id)?.uuidString.lowercased() == id
    }

    /// The apps with a user interface that are not Sill and not a helper or service of another app.
    private static func userFacing(_ found: [InstalledApps.App], ownBundleID: String?,
                                   ownBundlePath: String?) -> [InstalledApps.App] {
        let own = ownBundleID?.lowercased()
        let ownPath = ownBundlePath.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
        // One mount table for the whole list: launchURL reads a volume's reachability from it.
        let mounted = InstalledApps.mounted()
        let eligible = found.filter { app in
            let id = app.bundleID.lowercased()
            let path = URL(fileURLWithPath: app.path).resolvingSymlinksInPath().path
            guard !id.isEmpty, id != own, path != ownPath,
                  let url = InstalledApps.launchURL(for: app.path, bundleID: app.bundleID, mounted: { mounted }),
                  let plist = try? NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist"), error: ()),
                  let info = plist as? [String: Any],
                  (info["CFBundleIdentifier"] as? String) == app.bundleID,
                  !plistBool(info["LSBackgroundOnly"]),        // a daemon or an agent with no UI
                  !plistBool(info["NSBGOnly"]),
                  !plistBool(info["LSUIElement"]),              // a helper, a service, a menu-bar agent
                  info["XPCService"] == nil,
                  let bundle = Bundle(url: url),
                  let executable = bundle.executableURL,
                  FileManager.default.isExecutableFile(atPath: executable.path),
                  (info["CFBundlePackageType"] as? String).map({ $0 == "APPL" }) ?? true
            else { return false }
            return true
        }
        // A helper or service whose id extends an app's (com.example.Host.helper) is folded under
        // that app, not offered beside it.
        let ids = Set(eligible.map { $0.bundleID.lowercased() })
        return eligible.filter { app in
            let id = app.bundleID.lowercased()
            return !ids.contains { $0 != id && id.hasPrefix($0 + ".") }
        }
    }

    /// A plist flag as a Bool: true, 1, or the string "1"/"true".
    private static func plistBool(_ value: Any?) -> Bool {
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber { return n.boolValue }
        if let s = value as? String { return s == "1" || s.lowercased() == "true" }
        return false
    }
}
