import ApplicationServices
import Carbon
import IOKit
import StreamProtocol

enum ScopedKeyboardDelivery {
    struct Result {
        var posted = 0
        var unsupported = 0
    }

    // A missing AX path means there is no window-bound target, even in manual mode.
    static func allowsFocus(hint: ScopedFieldFocus.State, live: ScopedFieldFocus.State?,
                            sameEditor: Bool) -> Bool {
        guard let live else { return false }
        return hint == .none || (hint == live && sameEditor)
    }

    static func allowsSecureInput(enabled: Bool, owner: pid_t?, app: pid_t, focused: pid_t,
                                  eligibleOwner: (pid_t) -> Bool) -> Bool {
        guard enabled else { return true }
        guard let owner, owner > 0, owner == app || owner == focused else { return false }
        return eligibleOwner(owner)
    }

    static func consoleSecureInputOwner() -> pid_t? {
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        guard root != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(root) }
        guard let users = IORegistryEntryCreateCFProperty(root, "IOConsoleUsers" as CFString,
                                                          kCFAllocatorDefault, 0)?.takeRetainedValue()
                as? [[String: Any]] else { return nil }
        let console = users.filter { $0["kCGSSessionOnConsoleKey"] as? Bool == true }
        guard console.count == 1, let raw = console.first?["kCGSSessionSecureInputPID"] as? Int,
              let pid = pid_t(exactly: raw), pid > 0 else { return nil }
        return pid
    }

    static func eligibleOwner(_ pid: pid_t) -> Bool {
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &path, UInt32(path.count))
        guard length > 0 else { return false }
        let executable = String(decoding: path.prefix(Int(length)).prefix(while: { $0 != 0 })
            .map { UInt8(bitPattern: $0) }, as: UTF8.self).split(separator: "/").last?.lowercased()
        return executable != nil && executable != "securityagent" && executable != "loginwindow"
    }

    private static func modifiersClear(ownShift: UInt32?) -> Bool {
        let prohibited: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand, .maskSecondaryFn,
                                        .maskShift, .maskAlphaShift]
        let states: [CGEventSourceStateID] = [.combinedSessionState, .hidSystemState]
        return states.allSatisfy { state in
            let held = CGEventSource.flagsState(state).intersection(prohibited)
            if held.isEmpty { return true }
            // Quartz reflects our shifted keyDown in both tables. Only its paired keyUp may
            // clear that flag, provided no physical modifier transition intervened.
            return held == .maskShift && ownShift == CGEventSource.counterForEventType(.hidSystemState, eventType: .flagsChanged)
                && !CGEventSource.keyState(state, key: CGKeyCode(kVK_RightShift))
        }
    }

    /// An incoming navigation press is paired here. Incoming releases cannot post a second event.
    /// Each edge uses a private source and must pass the caller's live authorization again.
    static func post(_ input: InputEvent, to pid: pid_t, layoutOnly: Bool,
                     ready: () -> Bool) -> Result {
        var result = Result()
        guard ScopedFieldFocus.accepts(input), CGPreflightPostEventAccess(),
              let source = CGEventSource(stateID: .privateState) else { return result }

        func press(_ code: CGKeyCode, units: [UInt16] = [], shifted: Bool = false,
                   unicodeFallback: Bool = false, layoutCurrent: () -> Bool = { true }) -> Bool {
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false) else { return false }
            down.flags = shifted ? .maskShift : []
            up.flags = []
            if !units.isEmpty {
                guard down.getIntegerValueField(.keyboardEventKeycode) == Int64(code) else { return false }
                down.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                if unicodeFallback {
                    var count = 0
                    var readback = [UInt16](repeating: 0, count: units.count)
                    down.keyboardGetUnicodeString(maxStringLength: units.count, actualStringLength: &count, unicodeString: &readback)
                    guard count == units.count, readback == units else { return false }
                }
            }
            func deliver(_ event: CGEvent, ownShift: UInt32? = nil) -> Bool {
                guard layoutCurrent(), ready(), modifiersClear(ownShift: ownShift) else { return false }
                if unicodeFallback {
                    guard !IsSecureEventInputEnabled() else { return false }
                    event.postToPid(pid)
                } else {
                    event.post(tap: .cghidEventTap)
                }
                return true
            }
            let modifierTransitions = shifted
                ? CGEventSource.counterForEventType(.hidSystemState, eventType: .flagsChanged) : nil
            return deliver(down) && deliver(up, ownShift: modifierTransitions)
        }

        switch input {
        case .key(let usage, true, let flags):
            guard let code = KeyStrokes.virtualKeys[usage == 0x58 ? 0x28 : usage] else { return result }
            if press(code, shifted: flags != 0) { result.posted += 1 }

        case .text(let text):
            let keyboard = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue()
            let identifier = keyboard.flatMap(ScopedKeyboardLayout.identifier)
            let keys = keyboard.flatMap(ScopedKeyboardLayout.layout)
            func layoutCurrent() -> Bool {
                guard let identifier, let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return false }
                return ScopedKeyboardLayout.identifier(current) == identifier
            }
            for character in text {
                let units = Array(String(character).utf16)
                if units.count == 1, let key = keys?[units[0]], identifier != nil {
                    guard press(key.code, units: units, shifted: key.shifted, layoutCurrent: layoutCurrent) else { break }
                } else if layoutOnly {
                    result.unsupported += 1
                    continue
                } else {
                    guard press(CGKeyCode.max, units: units, unicodeFallback: true) else { break }
                }
                result.posted += 1
            }
        default:
            break
        }
        return result
    }
}
