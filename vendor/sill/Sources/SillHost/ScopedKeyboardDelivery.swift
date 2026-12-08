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
        guard let owner, owner > 0, owner == app, focused == app else { return false }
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
        guard let executable else { return false }
        return eligibleExecutable(executable)
    }

    static func eligibleExecutable(_ executable: String) -> Bool {
        !["securityagent", "loginwindow", "coreautha", "authorizationhost",
          "coreservicesuiagent", "authenticationservicesagent"].contains(executable)
    }

    static func allowsSystemFocus(app: pid_t, focusedPID: pid_t, focused: AXUIElement,
                                  read: (AXUIElement, String) -> AXUIElement?,
                                  menuCount: () -> Int? = visibleMenuWindowCount) -> Bool {
        let system = AXUIElementCreateSystemWide()
        // The bounded reads set a process-wide timeout on the system object. Restore the
        // host's 50 ms setting used by the popup, divider and wheel paths.
        defer { AXUIElementSetMessagingTimeout(system, 0.05) }
        var systemPID: pid_t = 0
        guard let systemApp = read(system, kAXFocusedApplicationAttribute),
              AXUIElementGetPid(systemApp, &systemPID) == .success,
              systemPID == app || systemPID == focusedPID,
              let systemFocused = read(system, kAXFocusedUIElementAttribute),
              CFEqual(systemFocused, focused) else { return false }
        return menuCount() == 0
    }

    static func visibleMenuWindowCount() -> Int? {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        let menuLevel = Int(CGWindowLevelForKey(.popUpMenuWindow))
        let cursorLevel = Int(CGWindowLevelForKey(.cursorWindow))
        // Native context menus and menu-bar drop-downs use the popup layer. The cursor is also
        // on screen at a higher layer, including while the desktop is idle.
        let curtains = RaisedCurtainRegistry.current()
        return windows.count { window in
            guard let layer = window[kCGWindowLayer as String] as? Int else { return false }
            guard layer >= menuLevel && layer != cursorLevel && (window[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { return false }
            let rawID = window[kCGWindowNumber as String]
            let id = (rawID as? UInt32) ?? (rawID as? NSNumber)?.uint32Value ?? 0
            let rawPID = window[kCGWindowOwnerPID as String]
            let owner = (rawPID as? pid_t) ?? (rawPID as? NSNumber).map { pid_t($0.int32Value) }
            return !DarkenFacts.isExactRaisedCurtain(windowID: id, pid: owner, curtains: curtains)
        }
    }

    private static func modifiersClear() -> Bool {
        let prohibited: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand, .maskSecondaryFn,
                                        .maskShift, .maskAlphaShift]
        return [CGEventSourceStateID.combinedSessionState, .hidSystemState].allSatisfy {
            CGEventSource.flagsState($0).intersection(prohibited).isEmpty
        }
    }

    enum Route: Equatable {
        case hid, process(pid_t)

        func post(_ event: CGEvent) {
            switch self {
            case .hid: event.post(tap: .cghidEventTap)
            case .process(let pid): event.postToPid(pid)
            }
        }
    }

    /// An incoming navigation press is paired here. Incoming releases cannot post a second event.
    /// Authorize each press once. Its release must follow even if the press moves focus.
    static func post(_ input: InputEvent, to pid: pid_t, layoutOnly: Bool,
                     canPost: () -> Bool = CGPreflightPostEventAccess,
                     modifiersClear: () -> Bool = modifiersClear,
                     emit: (Route, CGEvent) -> Void = { $0.post($1) },
                     ready: () -> Bool) -> Result {
        var result = Result()
        guard ScopedFieldFocus.accepts(input), canPost(),
              let source = CGEventSource(stateID: .privateState) else { return result }

        func press(_ code: CGKeyCode, units: [UInt16] = [], flags: CGEventFlags = [],
                   unicodeFallback: Bool = false, layoutCurrent: () -> Bool = { true }) -> Bool {
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false) else { return false }
            down.flags = flags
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
            guard ready(), layoutCurrent(), modifiersClear(),
                  !unicodeFallback || !IsSecureEventInputEnabled() else { return false }
            let route: Route = unicodeFallback ? .process(pid) : .hid
            emit(route, down)
            emit(route, up)
            return true
        }

        switch input {
        case .key(let usage, true, let flags):
            guard let code = KeyStrokes.virtualKeys[usage == 0x58 ? 0x28 : usage] else { return result }
            // Accepted bits only: caps lock, shift, control, option, command. Numeric pad stays off
            // this event, and a shortcut is never rewritten as Shift.
            if press(code, flags: CGEventFlags(rawValue: KeyStrokes.flags(fromDevice: flags))) { result.posted += 1 }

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
                    guard press(key.code, units: units, flags: key.shifted ? .maskShift : [], layoutCurrent: layoutCurrent) else { break }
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
