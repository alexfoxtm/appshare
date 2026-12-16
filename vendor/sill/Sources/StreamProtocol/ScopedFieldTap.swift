import Foundation

public enum ScopedFieldTap {
    public static let generation = 1
    /// Hello `mirrorFieldTap` and `ViewerMirrorState.fieldTap`: the same tag on a Full Screen Mirror release, with the
    /// Mirror control scope as `fieldTapScope`, echoed in kind 207 (`ScopedFieldFocus.fieldTap`).
    public static let mirrorGeneration = 1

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

    /// A Full Screen Mirror release tagged with the viewer's fresh lowercase-UUID token:
    /// `{"pointer":{"_0":"leftUp","x":…,"y":…,"fieldTap":token,"fieldTapScope":controlScope}}`. The sender adds
    /// `scopedWindowSwitch` (the control scope) as for every Mirror input (`ScopedWindowSwitch.encode`). Nil unless the
    /// event is a left-button release and both values are lowercase UUIDs.
    public static func taggedMirrorRelease(_ event: InputEvent, fieldTap: String, scope: String) -> Data? {
        guard case .pointer(.leftUp, _, _, _) = event, ScopedFieldEdit.isValidToken(fieldTap),
              ScopedFieldEdit.isValidToken(scope),
              var object = (try? JSONSerialization.jsonObject(with: Wire.encode(event))) as? [String: Any],
              var pointer = object["pointer"] as? [String: Any] else { return nil }
        pointer["fieldTap"] = fieldTap
        pointer["fieldTapScope"] = scope
        object["pointer"] = pointer
        return try? JSONSerialization.data(withJSONObject: object)
    }
}
