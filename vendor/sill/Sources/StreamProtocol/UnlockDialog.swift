import Foundation

/// App Windows, both ways (kind 221): the Mac unlock dialog that already belongs to the shared app.
///
/// A device says `Hello.unlockDialog` 2. While that app is shared with control, the host sends `show` when the
/// system card for that app is uncovered, and `hide` when it is gone, covered, or for another app. The device
/// shows the card's own Use Mac Password and Cancel titles and, when `passwordField` is true, types into the
/// password field the card already has. A press comes back as `press`. Typed text is an ordinary input event
/// stamped with `unlockDialog`, not a copy of the field. Touch ID is not approved here.
///
/// Wire (JSON, at most `maxPayloadBytes`, unknown keys ignored):
/// - host → device `{"op":"show","scope":S,"target":T,"prompt":"…","useMacPassword":"…"?,"cancel":"…"?,"passwordField":true}`
/// - host → device `{"op":"hide","scope":S}`
/// - device → host `{"op":"press","scope":S,"target":T,"button":"useMacPassword|cancel"}`
public struct UnlockDialog: Codable, Equatable, Sendable {
    // Generation 1 used kind 220, now assigned to sudo approval.
    public static let generation = 2
    public static let maxPayloadBytes = 1024

    public enum Op: String, Codable, Sendable { case show, hide, press }
    public enum Button: String, Codable, Sendable { case useMacPassword, cancel }

    public let op: Op
    public let scope: String
    public let target: String?
    public let prompt: String?
    public let useMacPassword: String?
    public let cancel: String?
    public let passwordField: Bool?
    public let button: Button?

    public init(op: Op, scope: String, target: String? = nil, prompt: String? = nil, useMacPassword: String? = nil,
                cancel: String? = nil, passwordField: Bool? = nil, button: Button? = nil) {
        self.op = op
        self.scope = scope
        self.target = target
        self.prompt = prompt
        self.useMacPassword = useMacPassword
        self.cancel = cancel
        self.passwordField = passwordField
        self.button = button
    }

    public static func show(scope: String, target: String, prompt: String, useMacPassword: String?, cancel: String?,
                            passwordField: Bool) -> Self {
        Self(op: .show, scope: scope, target: target, prompt: prompt, useMacPassword: useMacPassword, cancel: cancel,
             passwordField: passwordField)
    }

    public static func hide(scope: String) -> Self {
        Self(op: .hide, scope: scope)
    }

    public static func press(scope: String, target: String, button: Button) -> Self {
        Self(op: .press, scope: scope, target: target, button: button)
    }

    public var isValid: Bool {
        guard WindowPickerMessage.isLowercaseUUID(scope) else { return false }
        switch op {
        case .show:
            guard let target, WindowPickerMessage.isLowercaseUUID(target), button == nil,
                  let prompt, Self.label(prompt, limit: 240), passwordField != nil,
                  Self.optionalLabel(useMacPassword), Self.optionalLabel(cancel),
                  useMacPassword != nil || cancel != nil else { return false }
            return true
        case .hide:
            return target == nil && prompt == nil && useMacPassword == nil && cancel == nil
                && passwordField == nil && button == nil
        case .press:
            guard let target, WindowPickerMessage.isLowercaseUUID(target), button != nil,
                  prompt == nil && useMacPassword == nil && cancel == nil && passwordField == nil else { return false }
            return true
        }
    }

    public static func decode(_ payload: Data) -> Self? {
        guard payload.count <= maxPayloadBytes, let message = Wire.decode(Self.self, from: payload),
              message.isValid else { return nil }
        return message
    }

    public var encoded: Data { Wire.encode(self) }

    /// An input event for the password field the shown card already has. Nil unless this is a `show` with that field.
    public func encodeInput(_ event: InputEvent) -> Data? {
        guard op == .show, passwordField == true, let target, isValid, Self.accepts(event),
              var object = (try? JSONSerialization.jsonObject(with: Wire.encode(event))) as? [String: Any] else { return nil }
        object[ScopedWindowSwitch.scopeKey] = scope
        object["unlockDialog"] = target
        return try? JSONSerialization.data(withJSONObject: object)
    }

    public static func accepts(_ event: InputEvent) -> Bool { ScopedFieldFocus.accepts(event) }

    /// True when the payload claims to be keystrokes for an unlock dialog, even if the claim is not this card.
    public static func tagged(_ payload: Data) -> Bool {
        guard payload.count <= 18_432,
              let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any] else { return false }
        return object["unlockDialog"] != nil
    }

    public static func matches(_ payload: Data, scope: String, target: String) -> Bool {
        guard payload.count <= 18_432, WindowPickerMessage.isLowercaseUUID(target),
              ScopedWindowSwitch.matches(payload, scope: scope),
              let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              object["unlockDialog"] as? String == target else { return false }
        return true
    }

    private static func optionalLabel(_ text: String?) -> Bool {
        text.map { label($0, limit: 80) } ?? true
    }

    private static func label(_ text: String, limit: Int) -> Bool {
        !text.isEmpty && text.count <= limit && text.unicodeScalars.allSatisfy { scalar in
            scalar.value >= 0x20 && scalar.value != 0x7F && !(0x2028...0x2029).contains(scalar.value)
        }
    }
}
