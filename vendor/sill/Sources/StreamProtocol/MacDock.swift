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
/// of its apps. An open may also send `"choose":true`, meaning this device can show a copy chooser. In Full Screen
/// Mirror an open also names `control`, the Mirror control scope the device showed at the tap
/// (`ViewerMirrorState.controlScope`, the one its Mirror input carries): the Mac opens nothing under any other
/// grant, so a delayed tap from before Stop Control never acts under the next Start Control.
/// `{"action":"openCopy","offer":…,"id":…}` opens one copy from a copy offer the Mac just gave this device. It
/// names no `choose` key. An older host ignores `choose` and refuses two copies as it does today; it cannot decode
/// `openCopy`, and only a host that sent a copy offer ever receives one.
/// Host → device: `{"catalog":{…}}` or `{"result":{…}}`. A result may carry `choose`, the copy list, only when
/// nothing was opened and there is no note. Ids are opaque lowercase UUIDs, new for each catalog and bound by the
/// Mac to the session and paired key that asked; the Mac resolves an id only to the Dock entry it verified itself,
/// so a device can name nothing else: no path, bundle, URL or command crosses the wire.
public enum MacDock {
    public static let version = 1
    /// Apps in one catalog. The Mac's Dock rarely holds more than 40.
    public static let maxApps = 64
    public static let maxName = 64
    public static let maxNote = 160
    public static let maxRequestBytes = 256
    /// Running copies one chooser may list. More than this keeps the earliest by launch.
    public static let maxCopies = 8
    /// The host read the Dock's own list (its running apps included, in their places).
    public static let liveOrder = "live"
    /// The host could only read the Dock's saved pinned apps: running apps that are not pinned are missing.
    public static let savedOrder = "saved"
}

/// Kind 218, device → host.
public struct MacDockRequest: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable { case request, open, openCopy }

    public var action: Action
    public var offer: String?
    public var id: String?
    /// Full Screen Mirror: the control scope shown at the tap. Nil in App Windows, and while Control is off.
    public var control: String?
    /// True only on `open`, and only when this device can show a copy chooser.
    public var choose: Bool?

    public init(action: Action, offer: String? = nil, id: String? = nil, control: String? = nil, choose: Bool? = nil) {
        self.action = action; self.offer = offer; self.id = id; self.control = control; self.choose = choose
    }

    public static func open(offer: String, id: String, control: String? = nil, choose: Bool? = nil) -> MacDockRequest {
        .init(action: .open, offer: offer, id: id, control: control, choose: choose)
    }

    public static func openCopy(offer: String, id: String, control: String? = nil) -> MacDockRequest {
        .init(action: .openCopy, offer: offer, id: id, control: control)
    }

    /// A bounded payload: a request names nothing; an open names two lowercase UUIDs, and a third for `control`.
    /// `choose` is accepted only on an open. `openCopy` names two lowercase UUIDs and an optional `control`, and no
    /// `choose` key. Any other key is ignored.
    public static func parse(_ payload: Data) -> MacDockRequest? {
        guard payload.count <= MacDock.maxRequestBytes,
              let request = try? JSONDecoder().decode(MacDockRequest.self, from: payload) else { return nil }
        switch request.action {
        case .request:
            guard request.choose == nil else { return nil }
            return request.offer == nil && request.id == nil && request.control == nil ? request : nil
        case .open:
            guard let offer = request.offer, let id = request.id,
                  WindowPickerMessage.isLowercaseUUID(offer), WindowPickerMessage.isLowercaseUUID(id),
                  request.control.map(WindowPickerMessage.isLowercaseUUID) ?? true else { return nil }
            return request
        case .openCopy:
            guard request.choose == nil, let offer = request.offer, let named = request.id else { return nil }
            let controlIsUUID = request.control.map { WindowPickerMessage.isLowercaseUUID($0) } ?? true
            guard WindowPickerMessage.isLowercaseUUID(offer), WindowPickerMessage.isLowercaseUUID(named),
                  controlIsUUID else { return nil }
            return MacDockRequest(action: .openCopy, offer: offer, id: named, control: request.control)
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

/// One running copy a device may pick. `label` is the app name numbered by launch, as the window list numbers it.
/// `detail` is the front window title, "No open window", or "Hidden". `launched` is Unix seconds; the device formats
/// the clock time.
public struct MacDockCopy: Codable, Equatable, Sendable {
    public var id: String
    public var label: String
    public var detail: String?
    public var launched: Int

    public init(id: String, label: String, detail: String? = nil, launched: Int) {
        self.id = id; self.label = label; self.detail = detail; self.launched = launched
    }
}

/// The copy list on a result that opened nothing. `offer` names this list; each pick sends it back as `openCopy`.
public struct MacDockCopies: Codable, Equatable, Sendable {
    public var offer: String
    public var copies: [MacDockCopy]

    public init(offer: String, copies: [MacDockCopy]) {
        self.offer = offer; self.copies = copies
    }
}

/// The answer to one open.
public struct MacDockResult: Codable, Equatable, Sendable {
    public var version: Int
    public var offer: String
    public var id: String
    /// True when the Mac opened or brought up the app (in App Windows: shared its window).
    public var opened: Bool
    /// Optional, privacy-safe: why it could not. Absent when `choose` is set.
    public var note: String?
    /// Set only when the device asked to choose and at least two copies can be chosen. Nothing was activated.
    public var choose: MacDockCopies?

    public init(offer: String, id: String, opened: Bool, note: String? = nil, choose: MacDockCopies? = nil) {
        self.version = MacDock.version; self.offer = offer; self.id = id; self.opened = opened
        self.note = note; self.choose = choose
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
        if let choose = result.choose {
            guard result.opened == false, result.note == nil, let copies = Self.copies(choose) else { return nil }
            return .result(MacDockResult(offer: result.offer, id: result.id, opened: false, choose: copies))
        }
        return .result(MacDockResult(offer: result.offer, id: result.id, opened: result.opened,
                                     note: result.note.map { $0.pickerBounded(MacDock.maxNote) }))
    }

    /// A copy list: 2…`maxCopies` copies, unique lowercase ids, cleaned non-empty labels, a bounded detail.
    /// Anything else drops the whole result.
    private static func copies(_ raw: MacDockCopies) -> MacDockCopies? {
        guard WindowPickerMessage.isLowercaseUUID(raw.offer),
              (2...MacDock.maxCopies).contains(raw.copies.count) else { return nil }
        var seen: Set<String> = []
        var copies: [MacDockCopy] = []
        for copy in raw.copies {
            let label = copy.label.pickerBounded(MacDock.maxName).trimmingCharacters(in: .whitespacesAndNewlines)
            guard WindowPickerMessage.isLowercaseUUID(copy.id), seen.insert(copy.id).inserted, !label.isEmpty else { return nil }
            copies.append(MacDockCopy(id: copy.id, label: label,
                                      detail: copy.detail.map { $0.pickerBounded(MacDock.maxNote) },
                                      launched: copy.launched))
        }
        return MacDockCopies(offer: raw.offer, copies: copies)
    }
}
