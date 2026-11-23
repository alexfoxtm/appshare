import Foundation

public enum ScopedFieldTap {
    public static let generation = 1

    public enum Decision: Equatable {
        case untagged
        case reject
        case accepted(String)
    }

    private struct Envelope: Decodable {
        struct Pointer: Decodable {
            private enum CodingKeys: String, CodingKey { case _0, fieldTap, fieldTapScope }
            let tagged: Bool
            let action: PointerAction?
            let fieldTap: String?
            let fieldTapScope: String?

            init(from decoder: Decoder) throws {
                let fields = try decoder.container(keyedBy: CodingKeys.self)
                tagged = fields.contains(.fieldTap) || fields.contains(.fieldTapScope)
                action = try? fields.decode(PointerAction.self, forKey: ._0)
                fieldTap = try? fields.decode(String.self, forKey: .fieldTap)
                fieldTapScope = try? fields.decode(String.self, forKey: .fieldTapScope)
            }
        }
        let pointer: Pointer
    }

    public static func decision(in payload: Data, expectedScope: @autoclosure () -> String?) -> Decision {
        guard let pointer = Wire.decode(Envelope.self, from: payload)?.pointer else { return .reject }
        guard pointer.tagged else { return .untagged }
        guard pointer.action == .leftUp, let identifier = pointer.fieldTap,
              ScopedFieldEdit.isValidToken(identifier), let scope = pointer.fieldTapScope,
              ScopedFieldEdit.isValidToken(scope), scope == expectedScope() else { return .reject }
        return .accepted(identifier)
    }
}
