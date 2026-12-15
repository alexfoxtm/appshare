import CoreGraphics
import Foundation
import StreamProtocol

/// One application tile of the Mac's Dock as the Mac verified it (kind 218, MacDock.swift). Only the host holds
/// the path and the bundle id; a device sees the name, the running dot, the icon and an opaque id.
package struct MacDockEntry: Equatable, Sendable {
    /// The canonical path of the verified `.app` bundle (symlinks resolved).
    package let bundlePath: String
    package let bundleID: String
    package let name: String
    package let running: Bool
    /// The tile's own path as the Dock lists it: an open needs the Dock to list it still (`stillDocked`).
    package let dockPath: String
    /// The verified installation at that path: an open needs the same one there still.
    package let installation: MacDockInstallation

    package init(bundlePath: String, bundleID: String, name: String, running: Bool, dockPath: String,
                 installation: MacDockInstallation) {
        self.bundlePath = bundlePath; self.bundleID = bundleID; self.name = name; self.running = running
        self.dockPath = dockPath; self.installation = installation
    }

    /// The key of this installation's icon: an app replaced or updated at the same path draws its own.
    package var iconKey: String { "\(bundlePath)\n\(installation.key)" }

    /// Whether the tile, verified again, leads to this same app: the same bundle path, bundle id and installation.
    package func isStill(bundlePath: String?, bundleID: String?, installation: MacDockInstallation?) -> Bool {
        bundlePath == self.bundlePath && bundleID == self.bundleID && installation == self.installation
    }

    /// Whether the Dock's list, read again, still has this tile. Compared as the Dock lists it, so the check
    /// follows no link and reads no file.
    package func stillDocked(in items: [MacDockLayout.Item]) -> Bool {
        items.contains { $0.url.standardizedFileURL.path == dockPath }
    }
}

/// Which installation a path holds: the bundle folder's file identity, and the identity, size and modification
/// time of its Info.plist and of the executable that Info.plist names. Another bundle put at the same path (even
/// one declaring the same bundle id), or one changed in place, reads differently. Reads metadata only.
package struct MacDockInstallation: Equatable, Sendable {
    package struct Stamp: Equatable, Sendable {
        package let device: UInt64
        package let inode: UInt64
        package let size: Int64
        package let modified: Int64
        package init(device: UInt64, inode: UInt64, size: Int64, modified: Int64) {
            self.device = device; self.inode = inode; self.size = size; self.modified = modified
        }
    }

    package let executablePath: String
    package let bundle: Stamp
    package let info: Stamp
    package let executable: Stamp

    package init(executablePath: String, bundle: Stamp, info: Stamp, executable: Stamp) {
        self.executablePath = executablePath; self.bundle = bundle; self.info = info; self.executable = executable
    }

    /// The installation at `bundlePath` now, or nil when its Info.plist names no executable or a file is missing.
    package static func read(bundlePath: String) -> MacDockInstallation? {
        guard let info = NSDictionary(contentsOf: URL(fileURLWithPath: bundlePath + "/Contents/Info.plist")),
              let name = info["CFBundleExecutable"] as? String, !name.isEmpty, !name.contains("/"),
              name != ".", name != ".." else { return nil }
        return stamped(bundlePath: bundlePath, executablePath: bundlePath + "/Contents/MacOS/" + name)
    }

    /// Whether `bundlePath` still holds this installation: three file-metadata reads, no file is opened.
    package func stillAt(_ bundlePath: String) -> Bool {
        Self.stamped(bundlePath: bundlePath, executablePath: executablePath) == self
    }

    private static func stamped(bundlePath: String, executablePath: String) -> MacDockInstallation? {
        guard let bundle = stamp(bundlePath, directory: true),
              let info = stamp(bundlePath + "/Contents/Info.plist", directory: false),
              let executable = stamp(executablePath, directory: false) else { return nil }
        return MacDockInstallation(executablePath: executablePath, bundle: bundle, info: info, executable: executable)
    }

    /// A folder is known by its identity alone: its own size and time change with what it lists.
    private static func stamp(_ path: String, directory: Bool) -> Stamp? {
        var st = stat()
        guard stat(path, &st) == 0, ((st.st_mode & S_IFMT) == S_IFDIR) == directory else { return nil }
        let device = UInt64(UInt32(bitPattern: st.st_dev)), inode = UInt64(st.st_ino)
        if directory { return Stamp(device: device, inode: inode, size: 0, modified: 0) }
        let modified = Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec)
        return Stamp(device: device, inode: inode, size: Int64(st.st_size), modified: modified)
    }

    var key: String {
        [bundle, info, executable].map { "\($0.device).\($0.inode).\($0.size).\($0.modified)" }.joined(separator: "-")
    }
}

/// A Dock open's last check, made on the main thread immediately before each thing the Mac does for it (an open, a
/// reopen, an activation, a window brought forward or unminimized), after every wait, in both viewer modes: the
/// Dock, read again now (`dock`), still lists the tile, the tile still leads to the offered bundle, and that bundle
/// is still the installation the catalog showed. Callers read their own live state (grant, display, lock) after
/// it. An app unpinned (its bundle still installed), its tile redirected to another app, or the app removed or
/// replaced during a launch, a capture-readiness wait, a window lookup or the Dock read itself gets nothing more done.
package struct MacDockActCheck: Sendable {
    package let entry: MacDockEntry
    private let dock: @Sendable () -> [MacDockLayout.Item]

    package init(entry: MacDockEntry, dock: @escaping @Sendable () -> [MacDockLayout.Item]) {
        self.entry = entry; self.dock = dock
    }

    package enum Verdict: Equatable, Sendable {
        case allowed
        /// The app at the tile's path is not the installation the catalog showed (removed, replaced, changed).
        case replaced
        /// The Dock no longer lists the tile.
        case undocked
    }

    /// The Dock first (the blocking read), so everything after it reads the state after it: the tile as the Dock
    /// lists it now, the app that listed path leads to now (symlinks resolved, as the catalog resolved it), which
    /// must be the offered bundle, and the installation there, which must be the one the catalog showed. A tile
    /// redirected to another app, or a bundle replaced while the Dock was read, is refused.
    package func verdict() -> Verdict {
        let items = dock()
        guard let tile = items.first(where: { $0.url.standardizedFileURL.path == entry.dockPath }) else { return .undocked }
        guard Self.target(of: tile.url) == entry.bundlePath,
              entry.installation.stillAt(entry.bundlePath) else { return .replaced }
        return .allowed
    }

    /// The bundle a listed Dock path leads to now, canonical as the catalog's verification makes it.
    package static func target(of listed: URL) -> String {
        listed.standardizedFileURL.resolvingSymlinksInPath().path
    }

    package func allows() -> Bool { verdict() == .allowed }

    /// What a device is told when the check refuses.
    package func note(_ verdict: Verdict) -> String? {
        switch verdict {
        case .allowed: nil
        case .replaced: "\(entry.name) is no longer available on this Mac."
        case .undocked: "\(entry.name) is no longer in the Mac’s Dock."
        }
    }
}

/// Full Screen Mirror's checks on a Dock open, made immediately before the Mac acts and again after any wait.
package enum MacDockMirrorGate {
    /// The open was made under the Mirror control grant the picture has now: the scope the device showed at the
    /// tap is the current one. Nil on either side refuses.
    package static func sameControl(tapped: String?, current: String?) -> Bool {
        guard let tapped, let current else { return false }
        return tapped == current
    }

    /// The display the picture shows, read live.
    package struct Display: Equatable, Sendable {
        package let online: Bool
        package let active: Bool
        package let uuid: String?
        package let bounds: CGRect
        package init(online: Bool, active: Bool, uuid: String?, bounds: CGRect) {
            self.online = online; self.active = active; self.uuid = uuid; self.bounds = bounds
        }
    }

    /// The picture's display is still that display: connected, awake, the same one, where it was.
    package static func sameDisplay(_ live: Display, uuid: String, bounds: CGRect) -> Bool {
        live.online && live.active && live.uuid?.lowercased() == uuid && live.bounds == bounds
    }

    /// The running copy looked up for the open, as it is now.
    package struct Instance: Equatable, Sendable {
        package let pid: Int32
        package let terminated: Bool
        package let bundleID: String?
        package let bundlePath: String?
        package init(pid: Int32, terminated: Bool, bundleID: String?, bundlePath: String?) {
            self.pid = pid; self.terminated = terminated; self.bundleID = bundleID; self.bundlePath = bundlePath
        }
    }

    package enum Effect: Equatable {
        /// Bring this exact running process forward, through Accessibility: nothing can launch.
        case bringForward(Int32)
        /// Open the verified bundle as a click on its Dock tile does: a running copy comes forward and reopens a
        /// window, a closed one launches. Only where the picture is the whole display.
        case open
        /// Nothing may happen.
        case refuse
    }

    /// What the open may do now. `restricted`: the picture lists its processes, so it can show only an app that is
    /// part of it already: the same running copy, still running, still that bundle, still admitted. `chosen`: the
    /// device picked this running copy, so it is brought forward by pid. A chosen copy never takes `.open`, where
    /// Launch Services would pick a copy by name. `chosen` defaults to false, so a single copy still opens by name
    /// where the picture is the whole display.
    package static func effect(for entry: MacDockEntry, lookedUp: Int32?, now: Instance?, restricted: Bool,
                               admitted: Bool, chosen: Bool = false) -> Effect {
        guard restricted || chosen else { return .open }
        guard let lookedUp, let now, now.pid == lookedUp, !now.terminated, now.bundleID == entry.bundleID,
              now.bundlePath == entry.bundlePath, admitted else { return .refuse }
        return .bringForward(lookedUp)
    }
}

/// Labels for a Dock tap that matches more than one running copy (pure). The order and numbering match the window
/// list: launch order, the first "Name" and the next "Name (2)". A copy with no positive pid or no launch cannot be
/// brought forward, so it is left out. Fewer than two that remain is nil, and the Mac keeps today's refusal.
package enum MacDockCopyLabels {
    package struct Row: Equatable, Sendable {
        package let pid: Int32
        package let launched: Int
        package let label: String
        package let detail: String
    }

    package static func make(name: String,
                             copies: [(pid: Int32, launched: TimeInterval?, frontTitle: String?, hidden: Bool)]) -> [Row]? {
        let kept = copies.enumerated().compactMap { index, copy -> (index: Int, pid: Int32, launched: TimeInterval)? in
            guard copy.pid > 0, let launched = copy.launched else { return nil }
            return (index, copy.pid, launched)
        }
        let ordered = kept.sorted { a, b in
            if a.launched != b.launched { return a.launched < b.launched }
            return a.index < b.index
        }
        guard ordered.count >= 2 else { return nil }
        let base = name.pickerBounded(MacDock.maxName).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty else { return nil }
        return ordered.prefix(MacDock.maxCopies).enumerated().map { offset, item in
            let source = copies[item.index]
            let numbered = offset == 0 ? base : "\(base) (\(offset + 1))"
            let label = numbered.pickerBounded(MacDock.maxName).trimmingCharacters(in: .whitespacesAndNewlines)
            let detail: String
            if source.hidden {
                detail = "Hidden"
            } else if let title = source.frontTitle?.pickerBounded(MacDock.maxName)
                .trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
                detail = title
            } else {
                detail = "No open window"
            }
            return Row(pid: item.pid, launched: Int(item.launched), label: label.isEmpty ? base : label,
                       detail: detail.pickerBounded(MacDock.maxNote))
        }
    }
}

/// The Dock catalogs the Mac gave out: one current catalog per session, bound to that session's paired key.
///
/// A new catalog replaces the session's previous one, which then resolves nothing. An open resolves only an id of
/// the session's current, unexpired catalog asked for with the same key under the same viewer-mode selection
/// (`scope`), and opens are spaced per key, so a device cannot hammer launches. Lock, Stop and revocation clear catalogs (`clear`, `revoke`); a closed session's goes
/// with it (`forget`).
///
/// A copy offer is a second map, one per session, held 60 s and used once. It is not the catalog: a fresh catalog
/// does not drop it, because both viewers ask for one after every result. It is bound by the same session, key,
/// selection and spacing, and `clear`, `forget` and `revoke` drop it too.
package struct MacDockOffers {
    package static let lifetime: TimeInterval = 120
    package static let copyLifetime: TimeInterval = 60
    package static let openSpacing: TimeInterval = 0.5
    package static let maxKeys = 64

    package enum Resolution: Equatable {
        case entry(MacDockEntry)
        /// Not this session's current catalog, or not one of its ids: the device should ask again.
        case stale
        /// Sooner than `openSpacing` after this key's last open: ignored.
        case tooSoon
    }

    package enum CopyResolution: Equatable {
        case choice(MacDockEntry, String, Int32, WindowOwnerLaunch)
        case stale
        case tooSoon
    }

    private struct Offer {
        let id: UUID
        let key: Data
        let scope: UUID
        let expires: TimeInterval
        let entries: [(id: UUID, entry: MacDockEntry)]
    }

    private struct CopyOffer {
        let id: UUID
        let key: Data
        let scope: UUID
        let expires: TimeInterval
        let entry: MacDockEntry
        let verifiedPath: String
        let choices: [(id: UUID, pid: Int32, launched: WindowOwnerLaunch)]
    }

    private var offers: [ObjectIdentifier: Offer] = [:]
    private var copyOffers: [ObjectIdentifier: CopyOffer] = [:]
    private var lastOpen: [Data: TimeInterval] = [:]

    package init() {}

    package var isEmpty: Bool { offers.isEmpty && copyOffers.isEmpty }

    /// A fresh catalog for this session, replacing its previous one: the opaque id of the catalog and of each entry,
    /// in the entries' order, capped at `MacDock.maxApps`.
    package mutating func issue(_ entries: [MacDockEntry], for session: ObjectIdentifier, key: Data, scope: UUID,
                                now: TimeInterval) -> (offer: UUID, ids: [UUID]) {
        let listed = entries.prefix(MacDock.maxApps).map { (id: UUID(), entry: $0) }
        let offer = Offer(id: UUID(), key: key, scope: scope, expires: now + Self.lifetime, entries: Array(listed))
        offers[session] = offer
        return (offer.id, listed.map(\.id))
    }

    /// The entry an open names: `stale` for an unknown, replaced or expired catalog, another key's or another
    /// selection's, or an id it does not hold; `tooSoon` for an open sooner than `openSpacing` after this key's last.
    package mutating func resolve(offer: String, id: String, for session: ObjectIdentifier, key: Data, scope: UUID,
                                  now: TimeInterval) -> Resolution {
        guard WindowPickerMessage.isLowercaseUUID(offer), WindowPickerMessage.isLowercaseUUID(id),
              let live = offers[session], live.key == key, live.scope == scope, now < live.expires,
              live.id.uuidString.lowercased() == offer,
              let found = live.entries.first(where: { $0.id.uuidString.lowercased() == id }) else { return .stale }
        if let last = lastOpen[key], now - last < Self.openSpacing { return .tooSoon }
        lastOpen[key] = now
        if lastOpen.count > Self.maxKeys, let oldest = lastOpen.min(by: { $0.value < $1.value })?.key {
            lastOpen[oldest] = nil
        }
        return .entry(found.entry)
    }

    /// A fresh copy list for this session, replacing its previous one. Independent of the catalog. The ids are new
    /// and follow `choices`, which the caller has already put in launch order, capped at `MacDock.maxCopies`.
    package mutating func issueCopies(_ choices: [(pid: Int32, launched: WindowOwnerLaunch)], entry: MacDockEntry,
                                     verifiedPath: String, for session: ObjectIdentifier, key: Data, scope: UUID,
                                     now: TimeInterval) -> (offer: UUID, ids: [UUID]) {
        let listed = choices.prefix(MacDock.maxCopies).map { (id: UUID(), pid: $0.pid, launched: $0.launched) }
        let offer = CopyOffer(id: UUID(), key: key, scope: scope, expires: now + Self.copyLifetime, entry: entry,
                              verifiedPath: verifiedPath, choices: Array(listed))
        copyOffers[session] = offer
        return (offer.id, listed.map(\.id))
    }

    /// The copy an `openCopy` names. The same session, key, selection and spacing as a catalog open. Expired, unknown
    /// or already used is `.stale`. The first successful resolve removes it.
    package mutating func resolveCopy(offer: String, id: String, for session: ObjectIdentifier, key: Data, scope: UUID,
                                     now: TimeInterval) -> CopyResolution {
        guard WindowPickerMessage.isLowercaseUUID(offer), WindowPickerMessage.isLowercaseUUID(id) else { return .stale }
        guard let live = copyOffers[session] else { return .stale }
        guard live.key == key else { return .stale }
        guard live.scope == scope else { return .stale }
        guard now < live.expires else { return .stale }
        guard live.id.uuidString.lowercased() == offer else { return .stale }
        guard let found = live.choices.first(where: { $0.id.uuidString.lowercased() == id }) else { return .stale }
        if let previous = lastOpen[key], now - previous < MacDockOffers.openSpacing { return .tooSoon }
        lastOpen[key] = now
        copyOffers.removeValue(forKey: session)
        if lastOpen.count > Self.maxKeys, let oldest = lastOpen.min(by: { $0.value < $1.value })?.key {
            lastOpen.removeValue(forKey: oldest)
        }
        return .choice(live.entry, live.verifiedPath, found.pid, found.launched)
    }

    package mutating func forget(_ session: ObjectIdentifier) {
        offers[session] = nil
        copyOffers[session] = nil
    }

    package mutating func revoke(key: Data) {
        offers = offers.filter { $0.value.key != key }
        copyOffers = copyOffers.filter { $0.value.key != key }
        lastOpen[key] = nil
    }

    package mutating func clear() {
        offers = [:]
        copyOffers = [:]
    }
}

/// The Dock's application tiles in its own visual order (pure, MacDockReader reads the live values).
package enum MacDockLayout {
    /// One child of the Dock's list as the accessibility tree reports it.
    package struct Tile: Equatable, Sendable {
        package let subrole: String?
        package let url: URL?
        package let running: Bool?
        package let position: CGPoint?
        package init(subrole: String?, url: URL?, running: Bool?, position: CGPoint?) {
            self.subrole = subrole; self.url = url; self.running = running; self.position = position
        }
    }

    package struct Item: Equatable, Sendable {
        package let url: URL
        package let running: Bool
        package init(url: URL, running: Bool) { self.url = url; self.running = running }
    }

    package static let applicationSubrole = "AXApplicationDockItem"

    /// What App Windows shares for a running Dock app, from the picker's sources for that app in the picker's own
    /// order (its most recent window first): its first window on screen, else a minimized or off-screen one (the
    /// share brings it up), else the app itself, which the share then opens a window for. Nil: nothing to share.
    package static func windowSource(_ own: [WindowPickerBroker.Source]) -> WindowPickerBroker.Source? {
        own.first(where: { $0.kind == .window })
            ?? own.first(where: { $0.kind == .minimized || $0.kind == .offscreen })
            ?? own.first(where: { if case .app = $0.kind { return true } else { return false } })
    }

    /// Application tiles with a file URL to a `.app`, in the list's order; separators, folders, files, minimized
    /// windows, the Trash and anything else are left out. When every kept tile has a position and they are not
    /// already in order along the Dock's axis (left to right, or top to bottom for a side Dock), they are sorted
    /// by it; ties keep the list's order. The same URL twice keeps its first place.
    package static func items(_ tiles: [Tile]) -> [Item] {
        let kept = tiles.filter { tile in
            tile.subrole == applicationSubrole && tile.url.map { $0.isFileURL && $0.pathExtension == "app" } == true
        }
        var ordered = kept
        let positions = kept.compactMap(\.position)
        if positions.count == kept.count, kept.count > 1 {
            let xs = positions.map(\.x), ys = positions.map(\.y)
            let vertical = (ys.max()! - ys.min()!) > (xs.max()! - xs.min()!)
            let axis: (Tile) -> CGFloat = { vertical ? $0.position!.y : $0.position!.x }
            ordered = kept.enumerated().sorted { a, b in
                let left = axis(a.element), right = axis(b.element)
                return left == right ? a.offset < b.offset : left < right
            }.map(\.element)
        }
        var seen: Set<String> = []
        return ordered.compactMap { tile in
            guard let url = tile.url, seen.insert(url.standardizedFileURL.path).inserted else { return nil }
            return Item(url: url.standardizedFileURL, running: tile.running ?? false)
        }
    }

    /// The saved pinned apps from the Dock's `persistent-apps` preference, in order: each entry's `tile-data`
    /// `file-data` `_CFURLString` (a file URL or, with `_CFURLStringType` 0, a plain path). Malformed entries are
    /// skipped; nothing else is read from them.
    package static func savedApps(_ value: Any?) -> [URL] {
        guard let array = value as? [Any] else { return [] }
        var seen: Set<String> = []
        return array.compactMap { element -> URL? in
            guard let entry = element as? [String: Any],
                  let tile = entry["tile-data"] as? [String: Any],
                  let file = tile["file-data"] as? [String: Any],
                  let string = file["_CFURLString"] as? String, !string.isEmpty, string.utf8.count <= 4096 else { return nil }
            let type = file["_CFURLStringType"] as? Int
            let url: URL?
            if type == 0 {
                url = string.hasPrefix("/") ? URL(fileURLWithPath: string) : nil
            } else {
                url = URL(string: string).flatMap { $0.isFileURL ? $0 : nil }
            }
            guard let url, url.pathExtension == "app", seen.insert(url.standardizedFileURL.path).inserted else { return nil }
            return url.standardizedFileURL
        }
    }
}
