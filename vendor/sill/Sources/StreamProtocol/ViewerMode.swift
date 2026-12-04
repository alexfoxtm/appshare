import Foundation

/// The presentation requested by a paired viewer. The host still owns capture and input grants.
public enum ViewerMode: String, Codable, CaseIterable, Sendable {
    case mirror, windows, terminal
}

public struct ViewerModeState: Codable, Equatable, Sendable {
    public static let version = 1
    public let generation: String
    public let offered: [ViewerMode]
    public let active: ViewerMode?
    public let note: String?

    public init(generation: String, offered: [ViewerMode], active: ViewerMode?, note: String? = nil) {
        self.generation = generation
        self.offered = offered
        self.active = active
        self.note = note
    }
}

/// A mode change is valid only for the exact offer on the authenticated connection.
public struct ViewerModeRequest: Codable, Equatable, Sendable {
    public let generation: String
    public let mode: ViewerMode

    public init(generation: String, mode: ViewerMode) {
        self.generation = generation
        self.mode = mode
    }

    public static func parse(_ payload: Data) -> ViewerModeRequest? {
        guard payload.count <= 256, let request = try? JSONDecoder().decode(Self.self, from: payload),
              WindowPickerMessage.isLowercaseUUID(request.generation) else { return nil }
        return request
    }
}
