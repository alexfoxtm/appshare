import AppKit
import ApplicationServices
import StreamProtocol

typealias ScopedTaskUI = ScopedTaskSurface<AXUIElement>

/// Presents window-bound controls over Sill's existing menu messages. App menu headings identify
/// the approved app. Their submenus can contain other windows, recent files, and commands routed
/// through the app's current responder. The shared window menu contains the approved actions.
@MainActor
final class ScopedTaskSurface<Element: Equatable> {
    struct Accessibility {
        let owner: (Element) -> pid_t?
        let attribute: (Element, String) -> Any?
        let children: (Element) -> [Element]?
        let hasSheets: (Element) -> Bool?
        let press: (Element) -> Bool
    }

    private enum Attachment: Equatable {
        case unavailable
        case window
        case dialog(Element)
    }

    private enum Action: Equatable {
        case press(Element)
        case quitSharedApp
    }

    private struct Control: Equatable {
        let action: Action
        let title: String
        let enabled: Bool
    }

    private static var windowMenu: String { "1000" }
    private static var dialogMenu: String { "1001" }
    private let window: Element
    private let app: Element
    private let owner: pid_t
    private let appName: String?
    private let ax: Accessibility
    private var headings: [MacMenuItem] = []
    private var attachment = Attachment.unavailable
    private var version = 0
    private var subscribed = false
    private var rate = RequestRate()
    private var lastPressToken = 0
    private var nextControlID = 0
    private var shown: [String: Control] = [:]

    init(window: Element, app: Element, owner: pid_t, appName: String?, accessibility: Accessibility) {
        self.window = window
        self.app = app
        self.owner = owner
        self.appName = appName
        self.ax = accessibility
    }

    func subscribe() -> MacMenu {
        if !subscribed {
            subscribed = true
            headings = appHeadings(before: Self.deadline())
            update(attachment: readAttachment(before: Self.deadline()).attachment)
        }
        return top()
    }

    var hasAttachedDialog: Bool {
        let deadline = Self.deadline()
        if hasSheets(before: deadline) == true { return true }
        // A capped read cannot build a menu, but it can still identify a sheet it includes.
        return children(of: window, before: deadline, allowCapped: true)?.contains { child in
            readChildDialog(child, before: deadline)?.isDialog == true
                && attribute(child, kAXParentAttribute, before: deadline) as? Element == window
        } == true
    }

    private static var childrenLimit: Int { 32 }

    static func hasAttachedDialog(in surface: ScopedTaskSurface<Element>?,
                                  matchingWindow: () -> ScopedTaskSurface<Element>?) -> Bool {
        (surface ?? matchingWindow())?.hasAttachedDialog == true
    }

    func refresh() -> MacMenu? {
        guard subscribed else { return nil }
        let current = readAttachment(before: Self.deadline()).attachment
        guard current != attachment else { return nil }
        update(attachment: current)
        return top()
    }

    func receive(_ message: StreamMessage, now: TimeInterval, quitScope: String? = nil,
                 prepareQuit: (pid_t) -> (() -> Bool)? = { _ in nil },
                 allowsAction: () -> Bool) -> MacMenu? {
        guard message.payload.count <= 4096 else { return nil }
        func hasQuitScope() -> Bool {
            quitScope.map { ScopedWindowSwitch.matches(message.payload, scope: $0) } == true
        }
        switch message.kind {
        case .fetchMenu:
            guard let request = Wire.decode(FetchMenu.self, from: message.payload) else { return nil }
            guard rate.allowFetch(now: now) else { return refusal(token: request.token, note: MenuRefusal.tooManyNote) }
            guard let id = request.id else { return subscribe() }
            return fetch(id, request: request, canQuit: { hasQuitScope() && prepareQuit(owner) != nil })
        case .pressMenuItem:
            guard let request = Wire.decode(PressMenuItem.self, from: message.payload),
                  let token = request.token, token > lastPressToken else { return nil }
            lastPressToken = token
            guard rate.allowPress(now: now) else {
                return refusal(token: token, pressed: false, note: MenuRefusal.tooManyNote)
            }
            return press(request, allowsAction: allowsAction, prepareQuit: { hasQuitScope() ? prepareQuit(owner) : nil })
        default:
            return nil
        }
    }

    private func fetch(_ id: String, request: FetchMenu, canQuit: () -> Bool) -> MacMenu {
        guard subscribed, request.version == version,
              ShownTitle.matches(now: top().menus?.first(where: { $0.id == id })?.title, shown: request.title) else {
            return refusal(token: request.token)
        }
        guard id == Self.windowMenu || id == Self.dialogMenu else {
            return MacMenu(version: version, answering: request.token, menu: id, items: [],
                           note: "Use the Mac for app-wide commands.")
        }
        let deadline = Self.deadline()
        let reading = readAttachment(before: deadline)
        guard reading.attachment == attachment,
              let contents = contents(before: deadline) else { return refusal(token: request.token) }
        var controls = contents.controls
        if id == Self.windowMenu, request.quitSharedApp == true, reading.modalKnown,
           hasSheets(before: deadline) == false,
           canQuit(), Self.now < deadline {
            controls.append(Control(action: .quitSharedApp, title: "Quit Shared App…", enabled: true))
        }
        let items = controls.map { control in
            let controlID: String
            if let previous = shown.first(where: { $0.value == control })?.key {
                controlID = previous
            } else {
                nextControlID += 1
                controlID = "\(id).\(nextControlID)"
            }
            return MacMenuItem(id: controlID, title: control.title, enabled: control.enabled,
                               action: control.action == .quitSharedApp ? "quitSharedApp" : nil)
        }
        shown = Dictionary(uniqueKeysWithValues: zip(items.compactMap(\.id), controls))
        let note = contents.label ?? (items.isEmpty ? "No controls are available for the shared window." : nil)
        return MacMenu(version: version, answering: request.token, menu: id, items: items, note: note)
    }

    private func press(_ request: PressMenuItem, allowsAction: () -> Bool,
                       prepareQuit: () -> (() -> Bool)?) -> MacMenu {
        let deadline = Self.deadline()
        guard subscribed, request.version == version, let id = request.id, let control = shown[id], control.enabled,
              ShownTitle.matches(now: control.title, shown: request.title) else {
            return refusal(token: request.token, pressed: false)
        }
        let reading = readAttachment(before: deadline)
        guard reading.attachment == attachment else { return refusal(token: request.token, pressed: false) }

        let perform: () -> Bool
        switch control.action {
        case .press(let element):
            guard contents(before: deadline)?.controls.contains(control) == true, allowsAction(), Self.now < deadline else {
                return refusal(token: request.token, pressed: false)
            }
            perform = { self.ax.press(element) }
        case .quitSharedApp:
            guard attachment == .window, reading.modalKnown, hasSheets(before: deadline) == false,
                  let quit = prepareQuit(), Self.now < deadline else {
                return refusal(token: request.token, pressed: false)
            }
            perform = quit
        }
        shown.removeAll()
        let pressed = perform()
        return MacMenu(version: version, answering: request.token, pressed: pressed,
                       note: pressed ? nil : MenuRefusal.unavailableNote)
    }

    private func update(attachment: Attachment) {
        self.attachment = attachment
        version += 1
        shown.removeAll()
        nextControlID = 0
    }

    private func top() -> MacMenu {
        let menus: [MacMenuItem]
        switch attachment {
        case .unavailable: menus = headings
        case .window:
            menus = [MacMenuItem(id: Self.windowMenu, title: "Shared Window", submenu: true)] + headings
        case .dialog:
            menus = [MacMenuItem(id: Self.dialogMenu, title: "Dialog", submenu: true)]
        }
        return MacMenu(version: version, app: appName, menus: menus)
    }

    private func refusal(token: Int?, pressed: Bool? = nil, note: String = MenuRefusal.changedNote) -> MacMenu {
        MacMenu(version: version, answering: token, pressed: pressed, note: note)
    }

    private func appHeadings(before deadline: TimeInterval) -> [MacMenuItem] {
        guard let bar = attribute(app, kAXMenuBarAttribute, before: deadline) as? Element,
              let children = children(of: bar, before: deadline) else { return [] }
        return children.enumerated().dropFirst().prefix(30).compactMap { index, child in
            let title = attribute(child, kAXTitleAttribute, before: deadline) as? String
            return MenuFormat.topItem(.init(title: title), index: index)
        }
    }

    /// A child from another process is never inspected, even if the root lists it.
    private func readChildDialog(_ child: Element, before deadline: TimeInterval) -> (isDialog: Bool, known: Bool)? {
        guard let role = attribute(child, kAXRoleAttribute, before: deadline) as? String else { return nil }
        if role == kAXSheetRole { return (true, true) }
        guard role == kAXWindowRole else { return (false, true) }
        guard let subrole = attribute(child, kAXSubroleAttribute, before: deadline) as? String else {
            return (false, false)
        }
        guard subrole == kAXDialogSubrole else { return (false, true) }
        guard let modal = attribute(child, kAXModalAttribute, before: deadline) as? Bool else { return (false, false) }
        return (modal, true)
    }

    private func readAttachment(before deadline: TimeInterval) -> (attachment: Attachment, modalKnown: Bool) {
        guard let children = children(of: window, before: deadline) else { return (.unavailable, false) }
        var dialogs: [Element] = []
        // An unreadable child window keeps its existing window controls, but cannot authorize an app-wide quit.
        var modalKnown = true
        for child in children {
            guard let reading = readChildDialog(child, before: deadline) else { return (.unavailable, false) }
            modalKnown = modalKnown && reading.known
            if reading.isDialog {
                guard attribute(child, kAXParentAttribute, before: deadline) as? Element == window else {
                    return (.unavailable, false)
                }
                dialogs.append(child)
            }
        }
        guard Self.now < deadline else { return (.unavailable, false) }
        if dialogs.count == 1, let dialog = dialogs.first { return (.dialog(dialog), modalKnown) }
        return (dialogs.isEmpty ? .window : .unavailable, modalKnown)
    }

    private func hasSheets(before deadline: TimeInterval) -> Bool? {
        guard Self.now < deadline, ax.owner(window) == owner else { return nil }
        return ax.hasSheets(window)
    }

    private func contents(before deadline: TimeInterval) -> (label: String?, controls: [Control])? {
        switch attachment {
        case .unavailable:
            return nil
        case .window:
            guard let button = attribute(window, kAXCloseButtonAttribute, before: deadline) as? Element,
                  belongs(button, to: window, before: deadline),
                  attribute(button, kAXRoleAttribute, before: deadline) as? String == kAXButtonRole,
                  attribute(button, kAXSubroleAttribute, before: deadline) as? String == kAXCloseButtonSubrole else {
                return (nil, [])
            }
            return (nil, [Control(action: .press(button), title: "Close Shared Window",
                                  enabled: attribute(button, kAXEnabledAttribute, before: deadline) as? Bool == true)])
        case .dialog(let dialog):
            guard let children = children(of: dialog, before: deadline) else { return nil }
            var buttons = [kAXDefaultButtonAttribute, kAXCancelButtonAttribute].compactMap {
                attribute(dialog, $0, before: deadline) as? Element
            }
            var label: String?
            for child in children {
                guard Self.now < deadline else { return nil }
                let role = attribute(child, kAXRoleAttribute, before: deadline) as? String
                if role == kAXButtonRole {
                    buttons.append(child)
                } else if role == kAXStaticTextRole, label == nil, belongs(child, to: dialog, before: deadline),
                          let value = attribute(child, kAXValueAttribute, before: deadline) as? String {
                    let text = SafeText.label(value, limit: 240)
                    if !text.isEmpty { label = text }
                }
            }
            var controls: [Control] = []
            for button in buttons where controls.count < 8 {
                guard !controls.contains(where: { $0.action == .press(button) }),
                      belongs(button, to: dialog, before: deadline),
                      attribute(button, kAXRoleAttribute, before: deadline) as? String == kAXButtonRole else { continue }
                let title = MenuFormat.displayTitle(
                    title: attribute(button, kAXTitleAttribute, before: deadline) as? String,
                    description: attribute(button, kAXDescriptionAttribute, before: deadline) as? String)
                guard !title.isEmpty else { continue }
                controls.append(Control(action: .press(button), title: title,
                                        enabled: attribute(button, kAXEnabledAttribute, before: deadline) as? Bool == true))
            }
            return Self.now < deadline ? (label, controls) : nil
        }
    }

    private func belongs(_ element: Element, to ancestor: Element, before deadline: TimeInterval) -> Bool {
        var node = element
        for _ in 0..<12 {
            guard node != ancestor,
                  let parent = attribute(node, kAXParentAttribute, before: deadline) as? Element,
                  node != parent else { return false }
            if parent == ancestor { return true }
            node = parent
        }
        return false
    }

    private func attribute(_ element: Element, _ name: String, before deadline: TimeInterval) -> Any? {
        guard Self.now < deadline, ax.owner(element) == owner else { return nil }
        return ax.attribute(element, name)
    }

    private func children(of element: Element, before deadline: TimeInterval, allowCapped: Bool = false) -> [Element]? {
        guard Self.now < deadline, ax.owner(element) == owner, let children = ax.children(element),
              allowCapped || children.count < Self.childrenLimit else { return nil }
        return children
    }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private static func deadline() -> TimeInterval { now + 0.08 }
}

extension ScopedTaskSurface where Element == AXUIElement {
    convenience init?(window: AXUIElement, process: NSRunningApplication) {
        let pid = process.processIdentifier
        guard pid != getpid() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        self.init(window: window, app: app, owner: pid, appName: process.localizedName.map { SafeText.label($0) },
                  accessibility: Accessibility(owner: { element in
            var owner: pid_t = 0
            return AXUIElementGetPid(element, &owner) == .success ? owner : nil
        }, attribute: { element, name in
            AXUIElementSetMessagingTimeout(element, 0.05)
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success,
                  let value else { return nil }
            switch name {
            case kAXMenuBarAttribute, kAXParentAttribute, kAXCloseButtonAttribute,
                 kAXDefaultButtonAttribute, kAXCancelButtonAttribute:
                guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
                return unsafeBitCast(value, to: AXUIElement.self)
            default:
                break
            }
            return value
        }, children: { element in
            AXUIElementSetMessagingTimeout(element, 0.05)
            var value: CFArray?
            guard AXUIElementCopyAttributeValues(element, kAXChildrenAttribute as CFString, 0, Self.childrenLimit, &value) == .success,
                  let children = value as? [CFTypeRef],
                  children.allSatisfy({ CFGetTypeID($0) == AXUIElementGetTypeID() }) else { return nil }
            return children.map { unsafeBitCast($0, to: AXUIElement.self) }
        }, hasSheets: { element in
            AXUIElementSetMessagingTimeout(element, 0.05)
            var count = 0
            switch AXUIElementGetAttributeValueCount(element, "AXSheets" as CFString, &count) {
            case .success: return count > 0
            case .attributeUnsupported, .noValue: return false  // Some apps expose sheets only through AXChildren.
            default: return nil
            }
        }, press: { element in
            AXUIElementSetMessagingTimeout(element, 0.12)
            return AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
        }))
    }
}
