import AppKit
import ApplicationServices
import Carbon
import CoreGraphics
import Darwin
import Foundation
import StreamProtocol

/// The live unlock card for one App Windows share. The shared window is not replaced. A covered or unrelated
/// window is hidden from the phone, and keystrokes go only to the card's own password field.
@MainActor
final class UnlockDialogSession {
    private var scope = ""
    private var target: String?
    private var windowID: UInt32?
    private var pid: pid_t?
    private var shown: UnlockDialog?

    /// A message to send, or nil when the phone already has the right card.
    func refresh(appName: String, sharedPID: pid_t, sharedWindowID: UInt32, scope: String) -> UnlockDialog? {
        guard WindowPickerMessage.isLowercaseUUID(scope) else { return stop() }
        self.scope = scope
        guard let live = Self.live(appName: appName, sharedPID: sharedPID, sharedWindowID: sharedWindowID) else {
            return hideIfShown()
        }
        if windowID == live.admitted.windowID, pid == live.admitted.pid, let target {
            return publish(Self.show(live.admitted, scope: scope, target: target))
        }
        let target = UUID().uuidString.lowercased()
        self.target = target
        windowID = live.admitted.windowID
        pid = live.admitted.pid
        return publish(Self.show(live.admitted, scope: scope, target: target))
    }

    private func publish(_ message: UnlockDialog) -> UnlockDialog? {
        guard message.isValid else { return hideIfShown() }
        guard message != shown else { return nil }
        shown = message
        return message
    }

    func stop() -> UnlockDialog? {
        hideIfShown()
    }

    func press(_ request: UnlockDialog, appName: String, sharedPID: pid_t, sharedWindowID: UInt32) -> Bool {
        guard request.op == .press, request.scope == scope, let target, request.target == target,
              let button = request.button, let windowID, let pid,
              let live = Self.live(appName: appName, sharedPID: sharedPID, sharedWindowID: sharedWindowID),
              live.admitted.windowID == windowID, live.admitted.pid == pid else { return false }
        let element: AXUIElement?
        let title: String?
        switch button {
        case .useMacPassword:
            element = live.useMacPassword
            title = live.admitted.useMacPassword
        case .cancel:
            element = live.cancel
            title = live.admitted.cancel
        }
        guard let element, let title, !title.isEmpty else { return false }
        AXUIElementSetMessagingTimeout(element, 0.12)
        return AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
    }

    func apply(_ event: InputEvent, payload: Data, appName: String, sharedPID: pid_t, sharedWindowID: UInt32) -> Bool {
        guard let shown, shown.passwordField == true, let target, let windowID, let pid,
              UnlockDialog.matches(payload, scope: scope, target: target), UnlockDialog.accepts(event),
              let live = Self.live(appName: appName, sharedPID: sharedPID, sharedWindowID: sharedWindowID),
              live.admitted.windowID == windowID, live.admitted.pid == pid, live.admitted.passwordField,
              let field = live.passwordField else { return false }
        AXUIElementSetMessagingTimeout(field, 0.05)
        _ = AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        guard Self.typing(live.admitted) else { return false }
        let result = ScopedKeyboardDelivery.post(event, to: pid, layoutOnly: true) {
            Self.typing(RelatedUnlockDialog.Admitted(windowID: windowID, pid: pid, frame: live.admitted.frame,
                                                     prompt: live.admitted.prompt,
                                                     useMacPassword: live.admitted.useMacPassword,
                                                     cancel: live.admitted.cancel, passwordField: true))
        }
        return result.posted > 0
    }

    private func hideIfShown() -> UnlockDialog? {
        let wasShown = shown != nil
        shown = nil
        target = nil
        windowID = nil
        pid = nil
        guard wasShown, WindowPickerMessage.isLowercaseUUID(scope) else { return nil }
        return UnlockDialog.hide(scope: scope)
    }

    private static func show(_ admitted: RelatedUnlockDialog.Admitted, scope: String, target: String) -> UnlockDialog {
        UnlockDialog.show(scope: scope, target: target, prompt: admitted.prompt,
                          useMacPassword: admitted.useMacPassword, cancel: admitted.cancel,
                          passwordField: admitted.passwordField)
    }

    private static func typing(_ admitted: RelatedUnlockDialog.Admitted) -> Bool {
        RelatedUnlockDialog.typingAllowed(admitted: admitted, secureInputEnabled: IsSecureEventInputEnabled(),
                                          secureInputOwner: ScopedKeyboardDelivery.consoleSecureInputOwner())
    }

    private struct Live {
        var admitted: RelatedUnlockDialog.Admitted
        var useMacPassword: AXUIElement?
        var cancel: AXUIElement?
        var passwordField: AXUIElement?
    }

    private static func live(appName: String, sharedPID: pid_t, sharedWindowID: UInt32) -> Live? {
        let windows = frontWindows()
        var cached: [UInt32: Read] = [:]
        let decision = RelatedUnlockDialog.decide(appName: appName, sharedPID: sharedPID, sharedWindowID: sharedWindowID,
                                                  windowsFrontToBack: windows) { id in
            guard let window = windows.first(where: { $0.id == id }) else { return nil }
            let read = read(window)
            if let read { cached[id] = read }
            return read?.controls
        }
        guard case .admit(let admitted) = decision,
              RelatedUnlockDialog.keepsCurrentShare(sharedWindowID: sharedWindowID, decision),
              let read = cached[admitted.windowID] else { return nil }
        return Live(admitted: admitted, useMacPassword: read.useMacPassword, cancel: read.cancel,
                    passwordField: read.passwordField)
    }

    private struct Read {
        var controls: [RelatedUnlockDialog.Control]
        var useMacPassword: AXUIElement?
        var cancel: AXUIElement?
        var passwordField: AXUIElement?
    }

    private static func frontWindows() -> [RelatedUnlockDialog.Window] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        var names: [pid_t: String] = [:]
        func executable(_ pid: pid_t) -> String {
            if let known = names[pid] { return known }
            let name = executableName(pid)
            names[pid] = name
            return name
        }
        return list.compactMap { info in
            guard let box = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: box as CFDictionary) else { return nil }
            let rawID = info[kCGWindowNumber as String]
            let id = (rawID as? UInt32) ?? (rawID as? NSNumber)?.uint32Value ?? 0
            let rawPID = info[kCGWindowOwnerPID as String]
            let pid = (rawPID as? pid_t) ?? (rawPID as? NSNumber).map { pid_t($0.int32Value) } ?? 0
            let alpha = (info[kCGWindowAlpha as String] as? Double)
                ?? (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            let owner = info[kCGWindowOwnerName as String] as? String
            return RelatedUnlockDialog.Window(id: id, pid: pid, executable: pid > 0 ? executable(pid) : "",
                                               frame: frame, alpha: alpha, onScreen: true,
                                               systemChrome: owner.map { RelatedUnlockDialog.chromeOwners.contains($0) } == true)
        }
    }

    private static func executableName(_ pid: pid_t) -> String {
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &path, UInt32(path.count))
        guard length > 0 else { return "" }
        let executable = String(decoding: path.prefix(Int(length)).prefix(while: { $0 != 0 })
            .map { UInt8(bitPattern: $0) }, as: UTF8.self).split(separator: "/").last?.lowercased()
        return executable ?? ""
    }

    private static func read(_ window: RelatedUnlockDialog.Window) -> Read? {
        guard let root = axWindow(pid: window.pid, size: window.frame.size) else { return nil }
        let deadline = ProcessInfo.processInfo.systemUptime + 0.08
        var read = Read(controls: [])
        var visited = 0
        func walk(_ element: AXUIElement, depth: Int) {
            guard ProcessInfo.processInfo.systemUptime < deadline, depth <= 8, visited < 80 else { return }
            visited += 1
            AXUIElementSetMessagingTimeout(element, 0.05)
            guard let role = string(element, kAXRoleAttribute) else { return }
            if role == "AXSecureTextField"
                || (role == (kAXTextFieldRole as String)
                    && string(element, kAXSubroleAttribute) == (kAXSecureTextFieldSubrole as String)) {
                let enabled = bool(element, kAXEnabledAttribute) == true
                read.controls.append(.passwordField(enabled: enabled))
                if enabled, read.passwordField == nil { read.passwordField = element }
                return
            }
            if role == (kAXStaticTextRole as String), let text = string(element, kAXValueAttribute) {
                read.controls.append(.prompt(text: String(text.prefix(500))))
            } else if role == (kAXButtonRole as String) {
                let title = string(element, kAXTitleAttribute) ?? string(element, kAXDescriptionAttribute) ?? ""
                let shown = String(title.prefix(80))
                if !RelatedUnlockDialog.normalizeTitle(shown).isEmpty {
                    read.controls.append(.button(title: shown))
                    switch RelatedUnlockDialog.normalizeTitle(shown) {
                    case "use mac password": if read.useMacPassword == nil { read.useMacPassword = element }
                    case "cancel": if read.cancel == nil { read.cancel = element }
                    default: break
                    }
                }
                return
            }
            for child in children(element) {
                walk(child, depth: depth + 1)
            }
        }
        walk(root, depth: 0)
        guard ProcessInfo.processInfo.systemUptime < deadline else { return nil }
        return read
    }

    private static func axWindow(pid: pid_t, size: CGSize) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.05)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement], !windows.isEmpty else { return nil }
        if windows.count == 1 { return windows[0] }
        let matched = windows.filter { element in
            guard let rect = rect(of: element) else { return false }
            return abs(rect.width - size.width) <= 8 && abs(rect.height - size.height) <= 8
        }
        return matched.count == 1 ? matched[0] : nil
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        var value: CFArray?
        guard AXUIElementCopyAttributeValues(element, kAXChildrenAttribute as CFString, 0, 32, &value) == .success,
              let children = value as? [CFTypeRef],
              children.allSatisfy({ CFGetTypeID($0) == AXUIElementGetTypeID() }) else { return [] }
        return children.map { unsafeBitCast($0, to: AXUIElement.self) }
    }

    private static func string(_ element: AXUIElement, _ name: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func bool(_ element: AXUIElement, _ name: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        if let flag = value as? Bool { return flag }
        if let number = value as? NSNumber { return number.boolValue }
        return nil
    }

    private static func rect(of element: AXUIElement) -> CGRect? {
        guard let origin = point(element, kAXPositionAttribute), let size = size(element, kAXSizeAttribute) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    private static func point(_ element: AXUIElement, _ name: String) -> CGPoint? {
        var point = CGPoint.zero
        guard let value = axValue(element, name), AXValueGetValue(value, .cgPoint, &point) else { return nil }
        return point
    }

    private static func size(_ element: AXUIElement, _ name: String) -> CGSize? {
        var size = CGSize.zero
        guard let value = axValue(element, name), AXValueGetValue(value, .cgSize, &size) else { return nil }
        return size
    }

    private static func axValue(_ element: AXUIElement, _ name: String) -> AXValue? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success, let value,
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        return (value as! AXValue)
    }
}
