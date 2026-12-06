import Foundation

public struct ScopedFieldFocus: Codable, Equatable, Sendable {
    public static let generation = 2

    public enum State: String, Codable, Sendable { case none, text, secure }

    public struct Frame: Codable, Equatable, Sendable {
        public let x: Double
        public let y: Double
        public let width: Double
        public let height: Double

        public init(x: Double, y: Double, width: Double, height: Double) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }

        var isValid: Bool {
            x >= 0 && y >= 0 && width > 0 && height > 0 && x + width <= 1 && y + height <= 1
        }
    }

    public let scope: String
    public let seq: Int64
    public let state: State
    public let frame: Frame?
    /// Full Screen Mirror: the viewer's token from the tagged release this text hint answers
    /// (`ScopedFieldTap.taggedMirrorRelease`). The host echoes it only when that exact release landed in the focused
    /// editor and only to a viewer whose list carried `ViewerMirrorState.fieldTap`. Nil on every other hint and from
    /// an older host; an older viewer ignores the key.
    public let fieldTap: String?

    public init(scope: String, seq: Int64, state: State, frame: Frame? = nil, fieldTap: String? = nil) {
        self.scope = scope
        self.seq = seq
        self.state = state
        self.frame = frame
        self.fieldTap = fieldTap
    }

    public static func decode(_ payload: Data) -> Self? {
        guard payload.count <= 512, let hint = Wire.decode(Self.self, from: payload),
              WindowPickerMessage.isLowercaseUUID(hint.scope), hint.seq > 0,
              hint.frame.map({ hint.state == .text && $0.isValid }) ?? true,
              hint.fieldTap.map({ hint.state == .text && WindowPickerMessage.isLowercaseUUID($0) }) ?? true else { return nil }
        return hint
    }

    public func follows(_ previous: Self?, scope expectedScope: String?) -> Bool {
        scope == expectedScope && (previous == nil || previous?.scope != scope || seq > (previous?.seq ?? 0))
    }

    public static func offeredScope(in list: WindowList, paired: Bool) -> String? {
        guard list.scopedFieldFocus == generation else { return nil }
        return ScopedWindowSwitch.pictureScope(in: list, paired: paired)
    }

    private struct Stamp: Decodable {
        let scopedFieldFocusSeq: Int64
        let scopedFieldManual: Bool?
    }

    public func encodeInput(_ event: InputEvent, manual: Bool = false) -> Data? {
        guard manual == (state == .none), Self.accepts(event),
              var object = (try? JSONSerialization.jsonObject(with: Wire.encode(event))) as? [String: Any] else { return nil }
        object[ScopedWindowSwitch.scopeKey] = scope
        object["scopedFieldFocusSeq"] = seq
        if manual { object["scopedFieldManual"] = true }
        return try? JSONSerialization.data(withJSONObject: object)
    }

    public func matchesInput(_ payload: Data) -> Bool {
        guard ScopedWindowSwitch.matches(payload, scope: scope),
              let stamp = Wire.decode(Stamp.self, from: payload), stamp.scopedFieldFocusSeq == seq else { return false }
        return state == .none ? stamp.scopedFieldManual == true : stamp.scopedFieldManual == nil
    }

    public static func accepts(_ event: InputEvent) -> Bool {
        switch event {
        case .text(let text):
            return !text.isEmpty && text.utf8.count <= 8_192 && text.utf16.allSatisfy {
                $0 >= 0x20 && !(0x7f...0x9f).contains($0) && !(0x2028...0x2029).contains($0)
                    && !(0xf700...0xf8ff).contains($0)
            }
        case .key(let usage, _, let modifiers):
            let shift: UInt64 = 1 << 17
            return modifiers & ~shift == 0 && [0x28, 0x29, 0x2a, 0x2b, 0x4c, 0x4f, 0x50, 0x51, 0x52, 0x58].contains(usage)
        default:
            return false
        }
    }
}
