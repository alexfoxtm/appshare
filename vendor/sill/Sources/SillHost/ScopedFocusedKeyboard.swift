import AppKit
import ApplicationServices
import Carbon
import StreamProtocol

/// Owns focus metadata and exact-editor input for one published scoped share.
@MainActor
final class ScopedFocusedKeyboard {
    private struct Focus: Equatable {
        var state: ScopedFieldFocus.State = .none
        var editor: AXUIElement?
        var focused: AXUIElement?
        var window: AXUIElement?
    }

    private struct Context {
        let path: [AXUIElement]
        let window: AXUIElement
        let focusedPID: pid_t
    }

    private let pid: pid_t
    private let app: AXUIElement
    private let scope: String
    private let target: () -> (AXUIElement, CGRect)?
    private let secureInputOwner: () -> pid_t?
    private let publish: (ScopedFieldFocus) -> Void
    private let requiresTapForFocus: Bool
    private var observation: AXObserver?
    private var activation: [NSObjectProtocol] = []
    private var pending: Task<Void, Never>?
    private var tapPoint: CGPoint?
    private var tapDeadline: TimeInterval?
    private var focus = Focus()
    private var hint: ScopedFieldFocus?

    init(pid: pid_t, scope: String, target: @escaping () -> (AXUIElement, CGRect)?,
         secureInputOwner: @escaping () -> pid_t? = ScopedKeyboardDelivery.consoleSecureInputOwner,
         requiresTapForFocus: Bool = false,
         publish: @escaping (ScopedFieldFocus) -> Void) {
        self.pid = pid
        self.app = AXUIElementCreateApplication(pid)
        self.scope = scope
        self.target = target
        self.secureInputOwner = secureInputOwner
        self.publish = publish
        self.requiresTapForFocus = requiresTapForFocus
        var observer: AXObserver?
        if AXObserverCreate(pid, { _, _, _, context in
            guard let context else { return }
            let watch = Unmanaged<ScopedFocusedKeyboard>.fromOpaque(context).takeUnretainedValue()
            Task { @MainActor [weak watch] in watch?.refresh() }
        }, &observer) == .success, let observer {
            let context = Unmanaged.passUnretained(self).toOpaque()
            AXUIElementSetMessagingTimeout(app, 0.025)
            AXObserverAddNotification(observer, app, kAXFocusedUIElementChangedNotification as CFString, context)
            AXObserverAddNotification(observer, app, kAXFocusedWindowChangedNotification as CFString, context)
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            observation = observer
        }
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didDeactivateApplicationNotification] {
            activation.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) {
                [weak self] _ in Task { @MainActor in self?.refresh() }
            })
        }
    }

    isolated deinit {
        pending?.cancel()
        if let observation {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observation), .commonModes)
        }
        for token in activation { NSWorkspace.shared.notificationCenter.removeObserver(token) }
    }

    func refresh(afterTapAt point: CGPoint? = nil) {
        if let point {
            tapPoint = point
            if requiresTapForFocus { tapDeadline = ProcessInfo.processInfo.systemUptime + 0.75 }
        }
        pending?.cancel()
        pending = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            self?.publishCurrent()
        }
    }

    private func publishCurrent() {
        let awaitingTap = requiresTapForFocus && tapDeadline.map { ProcessInfo.processInfo.systemUptime < $0 } == true
        let point = !requiresTapForFocus || awaitingTap ? tapPoint : nil
        if !awaitingTap {
            tapPoint = nil
            tapDeadline = nil
        }
        defer {
            if requiresTapForFocus, tapPoint != nil,
               tapDeadline.map({ ProcessInfo.processInfo.systemUptime < $0 }) == true {
                refresh()
            }
        }
        let access = ScopedAXAccess()
        let window = target()
        let current = readContext(window: window?.0, access: access).map { readFocus($0, access: access) } ?? Focus()
        let tappedEditor = point.flatMap { point in
            current.editor.flatMap { access.frame(of: $0)?.contains(point) }
        } == true
        if requiresTapForFocus {
            if current.state == .text {
                // The focused editor may survive a toolbar click or change through Tab/Return.
                // Keep observing it without reopening a keyboard the person dismissed.
                guard tappedEditor else {
                    focus = current
                    return
                }
                tapPoint = nil
                tapDeadline = nil
            } else if current.state == .secure {
                tapPoint = nil
                tapDeadline = nil
            }
        }
        if hint != nil, current == focus {
            // A re-tap can reopen the keyboard without an AX focus-change notification.
            guard tappedEditor else { return }
        }
        focus = current
        var frame: ScopedFieldFocus.Frame?
        if current.state == .text, let editor = current.editor, let bounds = window?.1,
           let rect = access.frame(of: editor)?.intersection(bounds), !rect.isEmpty, bounds.width > 0, bounds.height > 0 {
            let x = (rect.minX - bounds.minX) / bounds.width
            let y = (rect.minY - bounds.minY) / bounds.height
            frame = .init(x: x, y: y, width: min(1 - x, rect.width / bounds.width),
                          height: min(1 - y, rect.height / bounds.height))
        }
        let next = ScopedFieldFocus(scope: scope, seq: (hint?.seq ?? 0) + 1, state: current.state, frame: frame)
        hint = next
        publish(next)
    }

    private var frontmost: Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }

    private func readContext(window: AXUIElement?, access: ScopedAXAccess) -> Context? {
        guard frontmost, AXIsProcessTrusted(), let window,
              let focusedWindow = access.element(app, kAXFocusedWindowAttribute),
              let focused = access.element(app, kAXFocusedUIElementAttribute) else { return nil }
        var focusedPID: pid_t = 0
        guard AXUIElementGetPid(focused, &focusedPID) == .success, focusedPID > 0,
              let path = ScopedAXPath.resolve(from: focused, through: window, withinBudget: { access.hasTime },
                                              allowed: { node in
                  var owner: pid_t = 0
                  return AXUIElementGetPid(node, &owner) == .success && (owner == pid || owner == focusedPID)
              }, parent: { access.element($0, kAXParentAttribute) }) else { return nil }
        if focusedWindow != window {
            guard path.contains(focusedWindow),
                  access.read(focusedWindow, kAXRoleAttribute) as? String == kAXSheetRole else { return nil }
        }
        return Context(path: path, window: focusedWindow, focusedPID: focusedPID)
    }

    private func readFocus(_ context: Context, access: ScopedAXAccess) -> Focus {
        for node in context.path {
            guard let protected = ScopedAXAccess.protection(node, prepare: access.prepare) else { return Focus() }
            if protected { return Focus(state: .secure, editor: node, focused: context.path.first, window: context.window) }
        }
        for node in context.path.dropLast() {
            guard let editor = ScopedAXAccess.textEditor(node, prepare: access.prepare, includeSearchField: true) else {
                return Focus()
            }
            if editor { return Focus(state: .text, editor: node, focused: context.path.first, window: context.window) }
        }
        return Focus()
    }

    @discardableResult
    func apply(_ event: InputEvent, payload: Data) -> Bool {
        guard let hint, hint.matchesInput(payload), let sharedWindow = target()?.0 else { return false }

        let result = ScopedKeyboardDelivery.post(event, to: pid, layoutOnly: hint.state != .text) {
            let access = ScopedAXAccess()
            guard target()?.0 == sharedWindow, let context = readContext(window: sharedWindow, access: access) else {
                refresh()
                return false
            }
            let current = hint.state == .none ? Focus() : readFocus(context, access: access)
            guard ScopedKeyboardDelivery.allowsFocus(hint: hint.state, live: current.state, sameEditor: current == focus),
                  target()?.0 == sharedWindow, let focused = context.path.first,
                  ScopedKeyboardDelivery.allowsSystemFocus(app: pid, focusedPID: context.focusedPID,
                                                            focused: focused, read: access.element) else {
                refresh()
                return false
            }
            let secureInput = IsSecureEventInputEnabled()
            return ScopedKeyboardDelivery.allowsSecureInput(enabled: secureInput,
                owner: secureInput ? secureInputOwner() : nil, app: pid, focused: context.focusedPID,
                eligibleOwner: ScopedKeyboardDelivery.eligibleOwner) && frontmost
        }
        return result.posted > 0
    }
}
