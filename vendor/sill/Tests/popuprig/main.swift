// Disposable Chromium page (fixture.html) in a throwaway Chrome profile. Proves a pointerdown-only
// menu ignores AXPress, opens on ScopedPopupClickPoster, stays in the same AX window, and selects Sonnet.
// Never touches any other app.
import AppKit
import ApplicationServices
import Carbon

let launchedPID = pid_t(CommandLine.arguments.dropFirst().first ?? "") ?? 0
var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok   \(what)" : "FAIL \(what)")
    if !ok { failures += 1 }
}
func pump(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

func attr(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}
func text(_ element: AXUIElement, _ name: String) -> String { attr(element, name) as? String ?? "" }
func children(_ element: AXUIElement) -> [AXUIElement] { attr(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
func frame(_ element: AXUIElement) -> CGRect {
    var origin = CGPoint.zero, size = CGSize.zero
    if let position = attr(element, kAXPositionAttribute) { AXValueGetValue(position as! AXValue, .cgPoint, &origin) }
    if let sizeValue = attr(element, kAXSizeAttribute) { AXValueGetValue(sizeValue as! AXValue, .cgSize, &size) }
    return CGRect(origin: origin, size: size)
}
func label(_ element: AXUIElement) -> String {
    for name in [kAXTitleAttribute as String, kAXDescriptionAttribute as String, kAXValueAttribute as String, "AXDOMIdentifier"] {
        let value = text(element, name)
        if !value.isEmpty { return value }
    }
    return ""
}

struct Found { var element: AXUIElement; var depth: Int }
func find(_ root: AXUIElement, limit: Int = 6000, match: (AXUIElement) -> Bool) -> Found? {
    var queue: [(AXUIElement, Int)] = [(root, 0)]
    var seen = 0
    while !queue.isEmpty, seen < limit {
        let (element, depth) = queue.removeFirst()
        seen += 1
        if depth > 0, match(element) { return Found(element: element, depth: depth) }
        if depth < 80 { children(element).forEach { queue.append(($0, depth + 1)) } }
    }
    return nil
}

func popupFlag(_ element: AXUIElement) -> Bool {
    ScopedPopupClick.hasPopup(from: attr(element, "AXHasPopup"))
}

func isTriggerRole(_ element: AXUIElement) -> Bool {
    let role = text(element, kAXRoleAttribute)
    let subrole = text(element, kAXSubroleAttribute)
    return role == "AXPopUpButton" || role == "AXButton" || subrole == "AXPopUpButton" || popupFlag(element)
}

/// Smallest popup or button whose name is the model control, not the document title.
func bestTrigger(in root: AXUIElement) -> Found? {
    var queue: [(AXUIElement, Int)] = [(root, 0)]
    var seen = 0
    var best: Found?
    var bestArea = CGFloat.greatestFiniteMagnitude
    while !queue.isEmpty, seen < 6000 {
        let (element, depth) = queue.removeFirst()
        seen += 1
        if depth > 0, label(element).contains("Model:"), isTriggerRole(element) {
            let box = frame(element)
            let area = box.width * box.height
            if area > 0, area < bestArea {
                best = Found(element: element, depth: depth)
                bestArea = area
            }
        }
        if depth < 80 { children(element).forEach { queue.append(($0, depth + 1)) } }
    }
    return best
}

func dumpModelNodes(_ root: AXUIElement) {
    var queue: [(AXUIElement, Int)] = [(root, 0)]
    var seen = 0
    var printed = 0
    print("accessibility tree (nodes that mention the model, plus popup roles):")
    while !queue.isEmpty, seen < 6000 {
        let (element, depth) = queue.removeFirst()
        seen += 1
        let name = label(element)
        if interesting(name) || isTriggerRole(element) {
            print("node depth=\(depth) role=\(text(element, kAXRoleAttribute)) subrole=\(text(element, kAXSubroleAttribute)) popup=\(popupFlag(element)) label=\(name) frame=\(frame(element))")
            printed += 1
            if printed >= 40 { break }
        }
        if depth < 80 { children(element).forEach { queue.append(($0, depth + 1)) } }
    }
    print("walked \(seen) nodes, printed \(printed)")
    if printed == 0 {
        var again: [(AXUIElement, Int)] = [(root, 0)]
        var shallow = 0
        while !again.isEmpty, shallow < 25 {
            let (element, depth) = again.removeFirst()
            print("shallow depth=\(depth) role=\(text(element, kAXRoleAttribute)) label=\(label(element))")
            shallow += 1
            if depth < 4 { children(element).forEach { again.append(($0, depth + 1)) } }
        }
    }
}

func interesting(_ name: String) -> Bool {
    name.contains("Fable") || name.contains("Sonnet") || name.contains("Model")
}

/// NSScreen.visibleFrame is Cocoa bottom-left. AX and CGWindow points are top-left.
func visibleFrames() -> [CGRect] {
    guard let primaryHeight = NSScreen.screens.first?.frame.height else { return [] }
    return NSScreen.screens.map { screen in
        let visible = screen.visibleFrame
        return CGRect(x: visible.minX, y: primaryHeight - visible.maxY, width: visible.width, height: visible.height)
    }
}

func field(_ title: String, _ key: String) -> String? {
    for part in title.split(separator: " ") {
        let pair = part.split(separator: "=", maxSplits: 1)
        if pair.count == 2, pair[0] == Substring(key) { return String(pair[1]) }
    }
    return nil
}

func windowNumber(_ info: [String: Any]) -> UInt32? {
    let raw = info[kCGWindowNumber as String]
    if let id = raw as? UInt32 { return id }
    if let id = raw as? Int, id >= 0 { return UInt32(id) }
    return (raw as? NSNumber)?.uint32Value
}
func ownerPID(_ info: [String: Any]) -> pid_t? {
    let raw = info[kCGWindowOwnerPID as String]
    if let pid = raw as? pid_t { return pid }
    if let pid = raw as? Int { return pid_t(pid) }
    return (raw as? NSNumber).map { pid_t($0.int32Value) }
}
func bounds(_ info: [String: Any]) -> CGRect? {
    (info[kCGWindowBounds as String] as? [String: Any]).flatMap { CGRect(dictionaryRepresentation: $0 as CFDictionary) }
}
func onScreen(_ pid: pid_t) -> [[String: Any]] {
    (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [])
        .filter { ownerPID($0) == pid }
}

@MainActor
func runRig() -> Never {
    guard AXIsProcessTrusted() else {
        print("FAIL Accessibility is not granted to this process")
        exit(2)
    }
    guard CGPreflightPostEventAccess() else {
        print("FAIL CGEvent post access is not granted")
        exit(2)
    }
    guard !IsSecureEventInputEnabled() else {
        print("FAIL secure event input is on")
        exit(2)
    }

    let pid = launchedPID
    var app = AXUIElementCreateApplication(pid)
    var window: AXUIElement?
    var trigger: Found?
    let deadline = Date().addingTimeInterval(20)
    while Date() < deadline {
        app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.4)
        AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        let windows = attr(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
        window = windows.first { text($0, kAXTitleAttribute).hasPrefix("Popup Fixture") }
        if let window, let found = bestTrigger(in: window) {
            trigger = found
            break
        }
        pump(0.25)
    }
    guard let window else {
        print("FAIL no Popup Fixture window for pid \(pid)")
        exit(1)
    }
    guard let trigger else {
        dumpModelNodes(window)
        print("FAIL the model button is not in the tree")
        exit(1)
    }
    let windowFrame = frame(window)
    guard let windowID = onScreen(pid).compactMap({ info -> UInt32? in
        guard let rect = bounds(info), abs(rect.minX - windowFrame.minX) < 3, abs(rect.minY - windowFrame.minY) < 3,
              abs(rect.width - windowFrame.width) < 3, abs(rect.height - windowFrame.height) < 3 else { return nil }
        return windowNumber(info)
    }).first else {
        print("FAIL no CG window matches the fixture frame \(windowFrame)")
        exit(1)
    }

    NSRunningApplication(processIdentifier: pid)?.activate()
    AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
    AXUIElementSetAttributeValue(window, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    pump(0.4)
    let role = text(trigger.element, kAXRoleAttribute)
    let subrole = text(trigger.element, kAXSubroleAttribute)
    let popup = attr(trigger.element, "AXHasPopup").map { String(describing: $0) } ?? "missing"
    let expanded = attr(trigger.element, "AXExpanded").map { String(describing: $0) } ?? "missing"
    var actions: CFArray?
    AXUIElementCopyActionNames(trigger.element, &actions)
    let names = (actions as? [String])?.joined(separator: ",") ?? ""
    var web = false
    var cursor: AXUIElement? = trigger.element
    for _ in 0..<80 {
        guard let node = cursor else { break }
        if text(node, kAXRoleAttribute) == "AXWebArea" || attr(node, "AXDOMIdentifier") != nil { web = true; break }
        cursor = attr(node, kAXParentAttribute).flatMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? unsafeBitCast($0, to: AXUIElement.self) : nil }
    }
    print("trigger role=\(role) subrole=\(subrole) hasPopup=\(popup) expanded=\(expanded) actions=\(names) depth=\(trigger.depth) web=\(web)")

    func title() -> String { text(window, kAXTitleAttribute) }
    func state() -> (model: String, open: String, opens: String, seq: String) {
        let current = title()
        return (field(current, "model") ?? "?", field(current, "open") ?? "?", field(current, "opens") ?? "?", field(current, "seq") ?? "")
    }
    let before = state()
    check(before.model == "Fable" && before.open == "0", "the menu starts closed on Fable (\(title()))")
    let point = CGPoint(x: frame(trigger.element).midX, y: frame(trigger.element).midY)
    print("trigger point \(point) window \(windowFrame)")
    let front = NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    var focusedWindow: CFTypeRef?
    let focused = AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &focusedWindow) == .success
        && focusedWindow.map { CFEqual($0, window) } == true
    let inside = ScopedPopupClick.strictlyInside(point, windowFrame)
    func isUncovered(_ point: CGPoint) -> Bool {
        guard let above = CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow, .excludeDesktopElements], windowID)
            as? [[String: Any]] else { return false }
        let covers: [ScopedPopupClick.Cover] = above.compactMap { info in
            guard let rect = bounds(info) else { return nil }
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            return .init(rect: rect, alpha: alpha, owner: info[kCGWindowOwnerName as String] as? String)
        }
        return !ScopedPopupClick.occluded(point, by: covers, unreadable: covers.count != above.count,
                                           visibleFrames: visibleFrames())
    }
    let uncovered = isUncovered(point)
    check(front, "the fixture app is frontmost")
    check(focused, "the fixture window is focused")
    check(inside, "the trigger point is inside the window frame")
    check(uncovered, "the trigger is uncovered")
    guard front, focused, inside, uncovered else { exit(1) }
    func isOwnedAndUnprotected(_ node: AXUIElement) -> Bool {
        var owner: pid_t = 0
        guard AXUIElementGetPid(node, &owner) == .success, owner == pid,
              AXUIElementSetMessagingTimeout(node, 0.025) == .success else { return false }
        let role = text(node, kAXRoleAttribute)
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(node, "AXProtectedContent" as CFString, &value)
        guard result == .attributeUnsupported || result == .noValue ||
            (result == .success && value.map { CFGetTypeID($0) == CFBooleanGetTypeID() } == true) else { return false }
        return !role.isEmpty && !ScopedPopupClick.roleIsProtected(role, subrole: text(node, kAXSubroleAttribute),
                                                                 protectedContent: value as? Bool)
    }
    func pathToFixture(from leaf: AXUIElement) -> [AXUIElement]? {
        let deadline = ProcessInfo.processInfo.systemUptime + 0.25
        return ScopedAXPath.resolve(from: leaf, through: window,
                                    withinBudget: { ProcessInfo.processInfo.systemUptime < deadline },
                                    allowed: isOwnedAndUnprotected, parent: { node in
            attr(node, kAXParentAttribute).flatMap {
                CFGetTypeID($0) == AXUIElementGetTypeID() ? unsafeBitCast($0, to: AXUIElement.self) : nil
            }
        })
    }
    func readyToClick(_ point: CGPoint, target: AXUIElement) -> Bool {
        guard AXIsProcessTrusted(), CGPreflightPostEventAccess(), !IsSecureEventInputEnabled(),
              NSEvent.pressedMouseButtons == 0, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              frame(window) == windowFrame, ScopedPopupClick.strictlyInside(point, windowFrame),
              let currentFocus = attr(app, kAXFocusedWindowAttribute), CFEqual(currentFocus, window) else { return false }
        var top: AXUIElement?
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.05)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &top) == .success,
              let top, isOwnedAndUnprotected(top),
              AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success,
              let hit, let path = pathToFixture(from: hit) else { return false }
        if path.contains(where: { CFEqual($0, target) }) { return isUncovered(point) }
        // Chrome can return the web area even when the open menu item is under the pointer.
        let targetFrame = frame(target)
        return !targetFrame.isEmpty &&
            targetFrame.insetBy(dx: -ScopedPopupClick.hitSlop, dy: -ScopedPopupClick.hitSlop).contains(point) &&
            pathToFixture(from: target) != nil && isUncovered(point)
    }
    func click(_ point: CGPoint, target: AXUIElement) -> Bool {
        guard readyToClick(point, target: target) else { return false }
        return ScopedPopupClickPoster.click(pid: pid, windowID: windowID, at: point, within: windowFrame) {
            readyToClick(point, target: target)
        }
    }
    let windowsBefore = onScreen(pid).count
    let openedByPointer = click(point, target: trigger.element)
    check(openedByPointer, "pointer down/up was posted")
    pump(0.6)
    let opened = state()
    check(opened.open == "1" && (Int(opened.opens) ?? 0) >= 1 && opened.seq.contains("d"),
          "pointerdown opened the menu (seq=\(opened.seq) open=\(opened.open) opens=\(opened.opens))")

    guard let sonnet = find(window, match: { label($0) == "Sonnet" || text($0, "AXDOMIdentifier") == "sonnet" }) else {
        print("FAIL Sonnet is not in the fixture window after open; title=\(title())")
        exit(1)
    }
    var portal = "separate-window"
    var ancestor: AXUIElement? = sonnet.element
    for _ in 0..<80 {
        guard let node = ancestor else { break }
        if text(node, kAXRoleAttribute) == kAXWindowRole as String, CFEqual(node, window) { portal = "in-window"; break }
        ancestor = attr(node, kAXParentAttribute).flatMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? unsafeBitCast($0, to: AXUIElement.self) : nil }
    }
    let windowsAfter = onScreen(pid).count
    print("sonnet role=\(text(sonnet.element, kAXRoleAttribute)) subrole=\(text(sonnet.element, kAXSubroleAttribute)) depth=\(sonnet.depth) portal=\(portal) windows \(windowsBefore)→\(windowsAfter)")
    check(portal == "in-window", "the menu is a portal inside the same AX window")

    let itemPoint = CGPoint(x: frame(sonnet.element).midX, y: frame(sonnet.element).midY)
    check(ScopedPopupClick.strictlyInside(itemPoint, windowFrame), "Sonnet is strictly inside the window")
    check(!readyToClick(itemPoint, target: trigger.element), "a different target outside the hit is refused")
    print("item point \(itemPoint)")
    let itemClicked = click(itemPoint, target: sonnet.element)
    check(itemClicked, "the menu item click was posted")
    pump(0.6)
    let chosen = state()
    check(chosen.model == "Sonnet", "the menu switched from Fable to Sonnet (\(title()))")
    print(failures == 0
          ? "popuprig: pointerdown opened the menu (\(portal)); Fable → Sonnet"
          : "popuprig: \(failures) failed")
    exit(failures == 0 ? 0 : 1)
}

MainActor.assumeIsolated { runRig() }
