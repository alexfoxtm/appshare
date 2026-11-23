import Foundation

/// A committed draft for the exact editor the Mac authorized. A button click is a separate message.
public struct ScopedFieldEdit: Codable, Equatable, Sendable {
    public static let maxTextBytes = 8 * 1024
    public static let maxPayloadBytes = 18 * 1024

    public let token: String
    public let text: String

    public init(token: String, text: String) {
        self.token = token
        self.text = text
    }

    public static func isValidToken(_ token: String) -> Bool {
        guard token.utf8.count == 36, let uuid = UUID(uuidString: token) else { return false }
        return uuid.uuidString.lowercased() == token
    }

    public static func isValidText(_ text: String) -> Bool {
        guard !text.isEmpty, text.utf8.count <= maxTextBytes else { return false }
        return text.unicodeScalars.allSatisfy { scalar in
            let code = scalar.value
            return code >= 0x20 && !(0x7f...0x9f).contains(code) && !(0x2028...0x202e).contains(code)
        }
    }
}

public struct ScopedFieldEditReply: Codable, Equatable, Sendable {
    public static let continuationGeneration = 1

    public enum Outcome: String, Codable, Sendable {
        case inserted
        case refused
        case unknown
    }

    public let token: String
    public let outcome: Outcome
    public let nextToken: String?

    public init(token: String, outcome: Outcome, nextToken: String? = nil) {
        self.token = token
        self.outcome = outcome
        self.nextToken = nextToken
    }
}
