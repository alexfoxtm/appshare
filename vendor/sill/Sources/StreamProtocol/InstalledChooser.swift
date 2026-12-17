import Foundation

// MARK: AppShare's installed-app chooser (kind 202)

/// The installed-app section of AppShare's exact-window chooser (the design's `Open an app` rows).
///
/// The phone names a row only by the Mac's per-offer opaque id, never a bundle id, path, pid or window
/// number. The Mac resolves that id against its own installed catalog for the live offer.
///
/// Device → host, kind 202:
/// - `{"action":"request","allApps":true}` asks for the installed catalog. Two keys, no page or offer.
/// - `{"action":"open","offer":O,"id":C}` asks the Mac to open one installed row without activating it,
///   switching desktops or starting a stream. Exactly three string keys.
///
/// Host → device: one `InstalledChooserReply` per open ask, or the ordinary window picker's catalog.
/// Nothing here grants a window, input or a picture.
public enum InstalledChooser {
    public static let version = 1
    /// Kind 202's cap, shared by both asks.
    public static let maxRequestBytes = WindowPickerMessage.maxPayloadBytes
    /// The open reply is small: a version, two ids, a result and a bounded sentence.
    public static let maxReplyBytes = 512
    /// The Mac's sentence, as every picker note.
    public static let maxNote = WindowPickerState.maxNote
    public static let zeroID = "00000000-0000-0000-0000-000000000000"

    /// A per-offer opaque id: a lowercase canonical UUID, never the zero UUID.
    public static func isOpaqueID(_ text: String) -> Bool {
        WindowPickerMessage.isLowercaseUUID(text) && text != zeroID
    }

    /// The Mac's sentence as the reply carries it: at most `maxNote` code points.
    public static func boundedNote(_ text: String) -> String { text.pickerBounded(maxNote) }

    /// Kind 202, device → host: the one catalog request or one bounded open ask.
    public enum Request: Equatable, Sendable {
        case catalog
        case open(offer: String, id: String)
    }

    private struct Ask: Decodable {
        var action: String
        var offer: String?
        var id: String?
        var allApps: Bool?
    }

    /// Decodes one of the two asks, or nil for anything else. The key sets are exact and each key
    /// appears once, so an open carries no page, icons, allApps, query or previews, and a catalog
    /// request carries no offer or id. Both ids are canonical and distinct.
    public static func parseRequest(_ payload: Data) -> Request? {
        guard payload.count <= maxRequestBytes,
              let ask = try? JSONDecoder().decode(Ask.self, from: payload),
              let object = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any] else { return nil }
        switch ask.action {
        case "request":
            guard ask.allApps == true, ask.offer == nil, ask.id == nil,
                  Set(object.keys) == ["action", "allApps"], payload.filter({ $0 == 58 }).count == 2 else { return nil }
            return .catalog
        case "open":
            guard ask.allApps == nil, let offer = ask.offer, let id = ask.id,
                  Set(object.keys) == ["action", "offer", "id"], payload.filter({ $0 == 58 }).count == 3,
                  isOpaqueID(offer), isOpaqueID(id), offer != id else { return nil }
            return .open(offer: offer, id: id)
        default:
            return nil
        }
    }
}

/// Kind 202's one-shot answer to an open ask: opened, already open, or could not open, with the Mac's
/// sentence. It never carries a window, a grant or a picture; the chooser's frozen list is unchanged.
public struct InstalledChooserReply: Codable, Equatable, Sendable {
    public enum Result: String, Codable, Sendable {
        /// The Mac started the app (it may have no window yet).
        case opened
        /// A process of that exact bundle was already running; the Mac started nothing.
        case alreadyOpen
        /// The Mac refused or the launch failed; `note` says why.
        case couldNotOpen
    }

    public var version: Int
    /// The offer and row id of the ask this answers, so a stale reply is dropped.
    public var offer: String
    public var id: String
    public var result: Result
    /// Optional, privacy-safe: the Mac's sentence, at most `InstalledChooser.maxNote` characters.
    public var note: String?

    public init(offer: String, id: String, result: Result, note: String? = nil) {
        self.version = InstalledChooser.version
        self.offer = offer
        self.id = id
        self.result = result
        self.note = note
    }

    /// The same reply with its note at the bound the wire allows; a reply without a note is unchanged.
    /// The code-point cap alone is not enough: a note in a 3- or 4-byte script can still encode past
    /// `maxReplyBytes`, so it is shortened (to nothing if that is what fits) until the encoded reply
    /// payload fits.
    public var bounded: InstalledChooserReply {
        guard let note else { return self }
        func reply(_ note: String) -> InstalledChooserReply {
            InstalledChooserReply(offer: offer, id: id, result: result, note: note)
        }
        var text = InstalledChooser.boundedNote(note)
        while Wire.encode(reply(text)).count > InstalledChooser.maxReplyBytes, !text.isEmpty {
            text.removeLast()
        }
        return reply(text)
    }

    /// A bounded payload naming a valid ask: version 1, two canonical distinct ids, a known result.
    /// A malformed id drops the whole reply; a long note is cut to the bound.
    public static func parse(_ payload: Data) -> InstalledChooserReply? {
        guard payload.count <= InstalledChooser.maxReplyBytes,
              let reply = Wire.decode(Self.self, from: payload),
              reply.version == InstalledChooser.version,
              InstalledChooser.isOpaqueID(reply.offer), InstalledChooser.isOpaqueID(reply.id),
              reply.offer != reply.id else { return nil }
        return InstalledChooserReply(offer: reply.offer, id: reply.id, result: reply.result,
                                     note: reply.note.map { $0.pickerBounded(InstalledChooser.maxNote) })
    }
}
