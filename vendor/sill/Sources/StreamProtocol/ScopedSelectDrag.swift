import Foundation

/// A completed text-selection stroke for one scoped publication.
public struct ScopedSelectDrag: Codable, Equatable, Sendable {
    public static let kind: UInt8 = 222
    public static let maxPayloadBytes = 2_048
    public static let maxPoints = 64
    public static let maxHeldMs = 10_000

    public struct Point: Codable, Equatable, Sendable {
        public let x: Double
        public let y: Double

        public init(x: Double, y: Double) {
            self.x = x
            self.y = y
        }

        public var isValid: Bool {
            x.isFinite && y.isFinite && (0..<1).contains(x) && (0..<1).contains(y)
        }

        public init(from decoder: Decoder) throws {
            var pair = try decoder.unkeyedContainer()
            x = try pair.decode(Double.self)
            y = try pair.decode(Double.self)
            guard pair.isAtEnd, isValid else {
                throw DecodingError.dataCorruptedError(in: pair, debugDescription: "Invalid stroke point")
            }
        }

        public func encode(to encoder: Encoder) throws {
            var pair = encoder.unkeyedContainer()
            try pair.encode(x)
            try pair.encode(y)
        }
    }

    public let grant: String
    public let stroke: String
    public let points: [Point]
    public let heldMs: Int

    public init(grant: UUID, stroke: UUID, points: [Point], heldMs: Int) {
        self.grant = grant.uuidString.lowercased()
        self.stroke = stroke.uuidString.lowercased()
        self.points = points
        self.heldMs = heldMs
    }

    public var isValid: Bool {
        Self.isCanonicalUUID(grant) && Self.isCanonicalUUID(stroke)
            && (2...Self.maxPoints).contains(points.count) && points.allSatisfy(\.isValid)
            && (0...Self.maxHeldMs).contains(heldMs)
    }

    public func encoded() -> Data? {
        guard isValid, let payload = try? JSONEncoder().encode(self), payload.count <= Self.maxPayloadBytes else {
            return nil
        }
        return payload
    }

    public static func decode(_ payload: Data) -> Self? {
        guard payload.count <= maxPayloadBytes, let stroke = try? JSONDecoder().decode(Self.self, from: payload),
              stroke.isValid else { return nil }
        return stroke
    }

    private static func isCanonicalUUID(_ value: String) -> Bool {
        UUID(uuidString: value)?.uuidString.lowercased() == value
    }
}
