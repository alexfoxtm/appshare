import Foundation

// MARK: AppShare's Mac Dock (kind 218)

/// The Mac's own Dock in both viewer modes (owner, 2026-12-06): one tile per Dock application, in the Mac's Dock
/// order, pinned apps that are closed as well as running ones, each with its own icon. One tap opens or brings up
/// that app: in Full Screen Mirror the Mac shows it in the live picture, in App Windows it shares that app's
/// window through the window picker's grant.
///
/// The host advertises `WindowList.macDock` 1 only to a paired, encrypted session on the local network that has a
/// viewer mode and may use the window picker, while the Mac is unlocked. A device sends kind 218 only to such a
/// host; an older host never gets one, and an older device ignores the key.
///
/// Device → host: `{"action":"request"}` asks for a fresh catalog; `{"action":"open","offer":…,"id":…}` opens one
/// of its apps. In Full Screen Mirror an open also names `control`, the Mirror control scope the device showed at
/// the tap (`ViewerMirrorState.controlScope`, the one its Mirror input carries): the Mac opens nothing under any
/// other grant, so a delayed tap from before Stop Control never acts under the next Start Control.
/// Host → device: `{"catalog":{…}}` or `{"result":{…}}`. Ids are opaque lowercase UUIDs, new for each
/// catalog and bound by the Mac to the session and paired key that asked; the Mac resolves an id only to the Dock
/// entry it verified itself, so a device can name nothing else: no path, bundle, URL or command crosses the wire.
public enum MacDock {
    public static let version = 1
    /// Apps in one catalog. The Mac's Dock rarely holds more than 40.
    public static let maxApps = 64
    public static let maxName = 64
    public static let maxNote = 160
    public static let maxRequestBytes = 256
    /// The host read the Dock's own list (its running apps included, in their places).
    public static let liveOrder = "live"
    /// The host could only read the Dock's saved pinned apps: running apps that are not pinned are missing.
    public static let savedOrder = "saved"
}

/// Kind 218, device → host.
public struct MacDockRequest: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable { case request, open }

    public var action: Action
    public var offer: String?
    public var id: String?
    /// Full Screen Mirror: the control scope shown at the tap. Nil in App Windows, and while Control is off.
    public var control: String?

    public init(action: Action, offer: String? = nil, id: String? = nil, control: String? = nil) {
        self.action = action; self.offer = offer; self.id = id; self.control = control
    }

    public static func open(offer: String, id: String, control: String? = nil) -> MacDockRequest {
        .init(action: .open, offer: offer, id: id, control: control)
    }

    /// A bounded payload: a request names nothing; an open names two lowercase UUIDs, and a third for `control`.
    public static func parse(_ payload: Data) -> MacDockRequest? {
        guard payload.count <= MacDock.maxRequestBytes,
              let request = try? JSONDecoder().decode(MacDockRequest.self, from: payload) else { return nil }
        switch request.action {
        case .request:
            return request.offer == nil && request.id == nil && request.control == nil ? request : nil
        case .open:
            guard let offer = request.offer, let id = request.id,
                  WindowPickerMessage.isLowercaseUUID(offer), WindowPickerMessage.isLowercaseUUID(id),
                  request.control.map(WindowPickerMessage.isLowercaseUUID) ?? true else { return nil }
            return request
        }
    }
}

/// One Dock application as a device sees it.
public struct MacDockApp: Codable, Equatable, Sendable {
    /// Lowercase opaque UUID, new for each catalog.
    public var id: String
    public var name: String
    /// True while the app runs on the Mac (its Dock tile has the dot).
    public var running: Bool
    /// The app's own icon: one base64 PNG in the picker's icon format (`WindowPickerIcon`).
    public var iconPNG: String?

    public init(id: String, name: String, running: Bool, iconPNG: String? = nil) {
        self.id = id; self.name = name; self.running = running; self.iconPNG = iconPNG
    }
}

public struct MacDockCatalog: Codable, Equatable, Sendable {
    public var version: Int
    /// Lowercase UUID naming this catalog; an open names it.
    public var offer: String
    public var apps: [MacDockApp]
    /// `MacDock.liveOrder` or `MacDock.savedOrder`.
    public var order: String
    /// Optional, privacy-safe: why the Dock is empty or partial.
    public var note: String?

    public init(offer: String, apps: [MacDockApp], order: String, note: String? = nil) {
        self.version = MacDock.version; self.offer = offer; self.apps = apps; self.order = order; self.note = note
    }
}

/// The answer to one open.
public struct MacDockResult: Codable, Equatable, Sendable {
    public var version: Int
    public var offer: String
    public var id: String
    /// True when the Mac opened or brought up the app (in App Windows: shared its window).
    public var opened: Bool
    /// Optional, privacy-safe: why it could not.
    public var note: String?

    public init(offer: String, id: String, opened: Bool, note: String? = nil) {
        self.version = MacDock.version; self.offer = offer; self.id = id; self.opened = opened; self.note = note
    }
}

/// Kind 218, host → device: exactly one of the two.
public enum MacDockMessage: Equatable, Sendable {
    case catalog(MacDockCatalog)
    case result(MacDockResult)

    private struct Envelope: Codable {
        var catalog: MacDockCatalog?
        var result: MacDockResult?
    }

    public var payload: Data {
        switch self {
        case .catalog(let catalog): return Wire.encode(Envelope(catalog: catalog, result: nil))
        case .result(let result): return Wire.encode(Envelope(catalog: nil, result: result))
        }
    }

    /// Validates what a device may show: version 1, lowercase UUIDs, unique app ids, at most `maxApps` apps, a
    /// known order, names and notes cleaned and bounded. A malformed icon drops only the icon; an app with no
    /// usable name or id drops the whole catalog, so a device never shows a Dock other than the Mac's.
    public static func parse(_ payload: Data) -> MacDockMessage? {
        guard payload.count <= StreamMessage.maxOtherHostPayload,
              let envelope = try? JSONDecoder().decode(Envelope.self, from: payload),
              (envelope.catalog == nil) != (envelope.result == nil) else { return nil }
        if let catalog = envelope.catalog {
            guard catalog.version == MacDock.version, WindowPickerMessage.isLowercaseUUID(catalog.offer),
                  catalog.order == MacDock.liveOrder || catalog.order == MacDock.savedOrder,
                  catalog.apps.count <= MacDock.maxApps else { return nil }
            var seen: Set<String> = []
            var apps: [MacDockApp] = []
            for app in catalog.apps {
                let name = app.name.pickerBounded(MacDock.maxName).trimmingCharacters(in: .whitespacesAndNewlines)
                guard WindowPickerMessage.isLowercaseUUID(app.id), seen.insert(app.id).inserted, !name.isEmpty else { return nil }
                apps.append(MacDockApp(id: app.id, name: name, running: app.running,
                                       iconPNG: app.iconPNG.flatMap { WindowPickerIcon.png($0) != nil ? $0 : nil }))
            }
            return .catalog(MacDockCatalog(offer: catalog.offer, apps: apps, order: catalog.order,
                                           note: catalog.note.map { $0.pickerBounded(MacDock.maxNote) }))
        }
        guard let result = envelope.result, result.version == MacDock.version,
              WindowPickerMessage.isLowercaseUUID(result.offer), WindowPickerMessage.isLowercaseUUID(result.id) else { return nil }
        return .result(MacDockResult(offer: result.offer, id: result.id, opened: result.opened,
                                     note: result.note.map { $0.pickerBounded(MacDock.maxNote) }))
    }
}
