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
            // Shift still only edits. Command, Option, and Control are in-app shortcuts, except the
            // system chords below, which stay on the Mac.
            let shift: UInt64 = 1 << 17
            let makers: UInt64 = (1 << 18) | (1 << 19) | (1 << 20)
            if modifiers & makers == 0 {
                return modifiers & ~shift == 0
                    && [0x28, 0x29, 0x2a, 0x2b, 0x4c, 0x4f, 0x50, 0x51, 0x52, 0x58].contains(usage)
            }
            let capsLock: UInt64 = 1 << 16
            let numericPad: UInt64 = 1 << 21
            guard modifiers & ~(makers | shift | capsLock | numericPad) == 0, shortcutKey(usage) else { return false }
            return !systemShortcut(usage: usage, modifiers: modifiers & (makers | shift))
        default:
            return false
        }
    }

    /// A key an app can bind. The modifier keys themselves (0xE0…0xE7) are not a shortcut.
    private static func shortcutKey(_ usage: UInt16) -> Bool {
        switch usage {
        case 0x04...0x38, 0x3A...0x45, 0x46...0x63, ISOKeyboard.nonUSBackslash, 0x68...0x73:
            return true
        default:
            return false
        }
    }

    /// Exact system chords. An extra modifier is a different shortcut, so ⌘Q is quit and ⌘⇧Q is Log Out.
    private static func systemShortcut(usage: UInt16, modifiers: UInt64) -> Bool {
        let shift: UInt64 = 1 << 17
        let control: UInt64 = 1 << 18
        let option: UInt64 = 1 << 19
        let command: UInt64 = 1 << 20
        if usage == 0x2C && (modifiers == command || modifiers == command | option) { return true } // Spotlight
        if usage == 0x2B && (modifiers == command || modifiers == command | shift) { return true } // app switcher
        if usage == 0x29 && modifiers == command | option { return true } // Force Quit
        if usage == 0x14 && modifiers == command | control { return true } // Lock Screen
        if usage == 0x14 && (modifiers == command | shift || modifiers == command | option | shift) { return true } // Log Out
        if usage == 0x52 && modifiers == control { return true } // Mission Control
        if usage == 0x51 && modifiers == control { return true } // Mission Control's application windows
        if (usage == 0x50 || usage == 0x4F) && modifiers == control { return true } // Spaces
        if (0x1E...0x26).contains(usage) && modifiers == control { return true } // Spaces, Desktop 1–9
        return false
    }
}
