import Carbon
import Foundation

enum ScopedKeyboardLayout {
    struct Key {
        let code: CGKeyCode
        let character: CGCharCode
        let shifted: Bool
    }

    private static let printableCodes = (0...UInt16(kVK_ANSI_Grave)).filter {
        $0 != kVK_Return && $0 != kVK_Tab
    } + [UInt16(kVK_JIS_Yen), UInt16(kVK_JIS_Underscore)]

    static func identifier(_ source: TISInputSource) -> String? {
        guard let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
    }

    static func layout(_ source: TISInputSource) -> [UInt16: Key]? {
        guard let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue()
        guard CFDataGetLength(data) > 0, let bytes = CFDataGetBytePtr(data) else { return nil }
        let keyboardType = UInt32(LMGetKbdType())
        return bytes.withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { layout in
            var keys: [UInt16: Key] = [:]
            for shifted in [false, true] {
                let modifier = shifted ? UInt32(shiftKey >> 8) : 0
                for code in printableCodes {
                    var dead: UInt32 = 0
                    var character: UniChar = 0
                    var count = 0
                    guard UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), modifier, keyboardType, 0,
                                         &dead, 1, &count, &character) == noErr,
                          dead == 0, count == 1, let scalar = UnicodeScalar(character),
                          !CharacterSet.controlCharacters.contains(scalar), keys[character] == nil else { continue }
                    keys[character] = Key(code: code, character: character, shifted: shifted)
                }
            }
            return keys
        }
    }
}
