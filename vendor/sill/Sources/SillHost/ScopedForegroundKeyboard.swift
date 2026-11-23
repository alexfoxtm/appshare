import AppKit
import ApplicationServices
import Carbon
import ScopedKeyboardBridge

/// A checked edit for one process. There is no system-wide Accessibility target.
@MainActor
struct ScopedForegroundKeyboard {
    typealias Delivery = @MainActor (_ settle: @MainActor (Int) async -> Bool, _ ready: @MainActor (Int) -> Bool) async -> Bool

    private struct Key {
        let code: CGKeyCode
        let character: CGCharCode
        let shifted: Bool
    }

    private static let modifiers: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand,
                                                   .maskAlphaShift, .maskSecondaryFn]
    private static let unicodeModifiers: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand,
                                                         .maskSecondaryFn]
    private static let printableCodes = (0...UInt16(kVK_ANSI_Grave)).filter {
        $0 != kVK_Return && $0 != kVK_Tab
    } + [UInt16(kVK_JIS_Yen), UInt16(kVK_JIS_Underscore)]

    let process: NSRunningApplication

    var available: Bool {
        !process.isTerminated && process.isActive && AXIsProcessTrusted() && !IsSecureEventInputEnabled()
    }

    /// Plan the entire edit before selecting text, including the single Delete for an empty replacement.
    func prepare(_ text: String) -> Delivery? {
        guard available else { return nil }
        if text.isEmpty, let delete = prepareDelete() { return delete }
        if let payload = ComposerUnicodePayload(text), let unicode = prepareUnicode(payload) {
            return unicode
        }
        guard Self.modifiersClear(.combinedSessionState),
              let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let identifier = Self.identifier(source) else { return nil }
        let keys: [Key]
        if text.isEmpty {
            keys = [Key(code: CGKeyCode(kVK_Delete), character: 0, shifted: false)]
        } else {
            guard let layout = Self.layout(source) else { return nil }
            var made: [Key] = []
            for code in text.utf16 {
                guard let key = layout[code] else { return nil }
                made.append(key)
            }
            keys = made
        }
        let pid = process.processIdentifier
        let application = AXUIElementCreateApplication(pid)
        guard AXUIElementSetMessagingTimeout(application, 0.025) == .success else { return nil }
        return { settle, ready in
            let clock = ContinuousClock()
            let deadline = clock.now + .milliseconds(750)
            @MainActor func stillCurrent(ownShift: Bool = false) -> Bool {
                guard available, let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
                      Self.identifier(current) == identifier else { return false }
                return Self.modifiersClear(.combinedSessionState, ignoring: ownShift ? .maskShift : []) &&
                    Self.modifiersClear(.hidSystemState) && clock.now < deadline
            }
            func post(_ code: CGKeyCode, _ character: CGCharCode, down: Bool) -> Bool {
                AppSharePostAppKey(application, pid, character, code, down) == .success
            }
            func press(_ key: Key) -> Bool {
                let down = post(key.code, key.character, down: true)
                let up = post(key.code, key.character, down: false)
                return down && up
            }
            for (index, key) in keys.enumerated() {
                if index > 0, !(await settle(index)) { return false }
                guard ready(index), stillCurrent() else { return false }
                if key.shifted {
                    let shiftDown = post(CGKeyCode(kVK_Shift), 0, down: true)
                    let typed = shiftDown && ready(index) && stillCurrent(ownShift: true) && press(key)
                    let shiftUp = post(CGKeyCode(kVK_Shift), 0, down: false)
                    guard typed, shiftUp else { return false }
                } else if !press(key) {
                    return false
                }
            }
            return true
        }
    }

    /// Single-line text in the qualified plain composer. A neutral keycode carries
    /// no letter or shortcut if the renderer ignores the Unicode payload.
    func prepareUnicode(_ payload: ComposerUnicodePayload) -> Delivery? {
        let units = payload.units
        guard available, CGPreflightPostEventAccess(), Self.unicodeModifiersClear(.combinedSessionState),
              Self.unicodeModifiersClear(.hidSystemState), let launched = WindowOwnerLaunch(app: process),
              let source = CGEventSource(stateID: .privateState) else { return nil }
        let key = CGKeyCode.max
        func event(down: Bool) -> CGEvent? {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down),
                  event.getIntegerValueField(.keyboardEventKeycode) == Int64(key) else { return nil }
            event.flags = []
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            var readback = [UInt16](repeating: 0, count: units.count)
            var count = 0
            event.keyboardGetUnicodeString(maxStringLength: units.count, actualStringLength: &count, unicodeString: &readback)
            return count == units.count && readback == units ? event : nil
        }
        guard let down = event(down: true), let up = event(down: false) else { return nil }
        let pid = process.processIdentifier
        return { _, ready in
            guard ready(0), available, CGPreflightPostEventAccess(),
                  let liveProcess = NSRunningApplication(processIdentifier: pid), launched.matches(liveProcess),
                  Self.unicodeModifiersClear(.combinedSessionState), Self.unicodeModifiersClear(.hidSystemState) else { return false }
            down.postToPid(pid)
            up.postToPid(pid)
            return true
        }
    }

    private func prepareDelete() -> Delivery? {
        guard available, CGPreflightPostEventAccess(), Self.unicodeModifiersClear(.combinedSessionState),
              Self.unicodeModifiersClear(.hidSystemState), let launched = WindowOwnerLaunch(app: process),
              let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Delete), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Delete), keyDown: false) else { return nil }
        down.flags = []
        up.flags = []
        let pid = process.processIdentifier
        return { _, ready in
            guard ready(0), available, CGPreflightPostEventAccess(),
                  let liveProcess = NSRunningApplication(processIdentifier: pid), launched.matches(liveProcess),
                  Self.unicodeModifiersClear(.combinedSessionState), Self.unicodeModifiersClear(.hidSystemState) else { return false }
            down.postToPid(pid)
            up.postToPid(pid)
            return true
        }
    }

    /// Submit a verified single-line field (e.g. Chrome address bar or search input) via Return.
    func submitReturn() -> Bool {
        guard available, Self.unicodeModifiersClear(.combinedSessionState),
              Self.unicodeModifiersClear(.hidSystemState), let launched = WindowOwnerLaunch(app: process) else { return false }
        let pid = process.processIdentifier
        guard let liveProcess = NSRunningApplication(processIdentifier: pid), launched.matches(liveProcess) else { return false }
        if CGPreflightPostEventAccess(), let source = CGEventSource(stateID: .privateState),
           let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Return), keyDown: true),
           let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Return), keyDown: false) {
            down.flags = []
            up.flags = []
            down.postToPid(pid)
            up.postToPid(pid)
            return true
        }
        let application = AXUIElementCreateApplication(pid)
        guard AXUIElementSetMessagingTimeout(application, 0.025) == .success else { return false }
        let down = AppSharePostAppKey(application, pid, 13, CGKeyCode(kVK_Return), true) == .success
        let up = AppSharePostAppKey(application, pid, 13, CGKeyCode(kVK_Return), false) == .success
        return down && up
    }

    private static func modifiersClear(_ state: CGEventSourceStateID, ignoring allowed: CGEventFlags = []) -> Bool {
        CGEventSource.flagsState(state).intersection(modifiers).subtracting(allowed).isEmpty
    }

    private static func unicodeModifiersClear(_ state: CGEventSourceStateID) -> Bool {
        CGEventSource.flagsState(state).intersection(unicodeModifiers).isEmpty
    }

    private static func identifier(_ source: TISInputSource) -> String? {
        guard let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
    }

    private static func layout(_ source: TISInputSource) -> [UInt16: Key]? {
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
