import Foundation

/// Device → host. `text` is the whole desired device segment.
public struct InlineFieldEdit: Codable, Equatable, Sendable {
    public static let maxTextBytes = 8 * 1024
    public static let maxPayloadBytes = 18 * 1024
    public static let backspaceGeneration = 1
    public static let submitGeneration = 1
    public static let maxBackspace = 64

    public let token: String
    public let revision: UInt64
    public let text: String
    /// Explicit, additional backward deletions before the device segment, in user-perceived characters.
    /// Only valid on a grant advertising the negotiated Backspace capability.
    public let backspace: Int?
    /// Optional explicit submit (Return) for a verified single-line field advertising `submit = 1`.
    public let submit: Bool?

    public init(token: String, revision: UInt64, text: String, backspace: Int? = nil, submit: Bool? = nil) {
        self.token = token
        self.revision = revision
        self.text = text
        self.backspace = backspace
        self.submit = submit
    }

    public static func isValidToken(_ token: String) -> Bool { ScopedFieldEdit.isValidToken(token) }

    /// CR and CRLF become LF; the host never sends a key, so a newline cannot submit.
    public static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    /// Printable Unicode plus LF (only for a multiline editor) and tab. Empty is valid.
    public static func isValidText(_ text: String, multiline: Bool) -> Bool {
        guard text.utf8.count <= maxTextBytes else { return false }
        return text.unicodeScalars.allSatisfy { scalar in
            let code = scalar.value
            if code == 0x0a { return multiline }
            if code == 0x09 { return true }
            return code >= 0x20 && !(0x7f...0x9f).contains(code) && !(0x2028...0x202e).contains(code)
        }
    }
}

/// Host → device, kind 203. `applied` carries the request's revision + 1 (the next request's);
/// `refused` and `unknown` echo the request's revision. After `unknown` the device stops until a
/// new grant: nothing replays automatically.
public struct InlineFieldEditReply: Codable, Equatable, Sendable {
    public enum Outcome: String, Codable, Sendable {
        case applied
        case refused
        case unknown
    }

    public let token: String
    public let revision: UInt64
    public let outcome: Outcome

    public init(token: String, revision: UInt64, outcome: Outcome) {
        self.token = token
        self.revision = revision
        self.outcome = outcome
    }
}
