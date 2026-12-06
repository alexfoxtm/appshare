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

    package init(bundlePath: String, bundleID: String, name: String, running: Bool) {
        self.bundlePath = bundlePath; self.bundleID = bundleID; self.name = name; self.running = running
    }
}

/// The Dock catalogs the Mac gave out: one current catalog per session, bound to that session's paired key.
///
/// A new catalog replaces the session's previous one, which then resolves nothing. An open resolves only an id of
/// the session's current, unexpired catalog asked for with the same key under the same viewer-mode selection
/// (`scope`), and opens are spaced per key, so a device cannot hammer launches. Lock, Stop and revocation clear catalogs (`clear`, `revoke`); a closed session's goes
/// with it (`forget`).
package struct MacDockOffers {
    package static let lifetime: TimeInterval = 120
    package static let openSpacing: TimeInterval = 0.5
    package static let maxKeys = 64

    package enum Resolution: Equatable {
        case entry(MacDockEntry)
        /// Not this session's current catalog, or not one of its ids: the device should ask again.
        case stale
        /// Sooner than `openSpacing` after this key's last open: ignored.
        case tooSoon
    }

    private struct Offer {
        let id: UUID
        let key: Data
        let scope: UUID
        let expires: TimeInterval
        let entries: [(id: UUID, entry: MacDockEntry)]
    }

    private var offers: [ObjectIdentifier: Offer] = [:]
    private var lastOpen: [Data: TimeInterval] = [:]

    package init() {}

    package var isEmpty: Bool { offers.isEmpty }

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


    package mutating func forget(_ session: ObjectIdentifier) { offers[session] = nil }

    package mutating func revoke(key: Data) {
        offers = offers.filter { $0.value.key != key }
        lastOpen[key] = nil
    }

    package mutating func clear() { offers = [:] }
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
