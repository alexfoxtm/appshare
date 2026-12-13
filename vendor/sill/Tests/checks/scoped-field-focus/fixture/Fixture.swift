import AppKit
import ApplicationServices
import Carbon

private struct Step {
    let label: String
    let protected: Bool
    let scalar: UInt32?

    static let steps = [true, false].flatMap { protected in
        [Step(label: "lowercase", protected: protected, scalar: 0x61),
         Step(label: "uppercase", protected: protected, scalar: 0x41),
         Step(label: "digit", protected: protected, scalar: 0x37),
         Step(label: "shiftedSymbol", protected: protected, scalar: 0x21),
         Step(label: "nonASCII", protected: protected, scalar: 0x1f642),
         Step(label: "backspace", protected: protected, scalar: nil)]
    }

    var text: String? { scalar.flatMap(UnicodeScalar.init).map(String.init) }
    var refuses: Bool { protected && label == "nonASCII" }
    var initial: String { scalar == nil ? String(UnicodeScalar(0x61)!) : "" }
}

private struct Exchange {
    let directory: URL

    func mark(_ name: String, _ counts: String = "") throws {
        try counts.write(to: directory.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    func awaitMark(_ name: String, attempts: Int = 120) async -> String? {
        let file = directory.appendingPathComponent(name)
        for _ in 0..<attempts {
            if let value = try? String(contentsOf: file, encoding: .utf8) { return value }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }
}

@main
@MainActor
final class Fixture: NSObject, NSApplicationDelegate {
    private let exchange: Exchange
    private let mode: String
    private let menu = NSMenu()
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 140),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
    private let secure = NSSecureTextField(frame: NSRect(x: 20, y: 82, width: 280, height: 26))
    private let plain = NSTextField(frame: NSRect(x: 20, y: 32, width: 280, height: 26))

    private init(exchange: Exchange, mode: String) {
        self.exchange = exchange
        self.mode = mode
    }

    static func main() async {
        let args = CommandLine.arguments
        guard args.count == 3 else { exit(1) }
        let exchange = Exchange(directory: URL(fileURLWithPath: args[2], isDirectory: true))
        if args[1] == "--preflight" {
            guard CGPreflightPostEventAccess(), AXIsProcessTrusted() else { print("driver.permissions=false"); exit(1) }
            for _ in 0..<50 {
                if hidIdle { exit(0) }
                try? await Task.sleep(for: .milliseconds(100))
            }
            print("driver.idle=false")
            exit(1)
        }
        if args[1] == "--post" {
            // The system-wide AX focus queries require this process to check in with AppKit.
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            app.finishLaunching()
            exit(await drive(exchange) ? 0 : 1)
        }
        if args[1] == "--suite-preflight" {
            let exists = await exchange.awaitMark("suite-ready") != nil
            let ready = exists && fixturePID(exchange) != nil && !IsSecureEventInputEnabled()
            print("suite.fixtureFrontmostAndSecureInputOff=\(ready)")
            exit(ready ? 0 : 1)
        }
        guard ["--observe", "--panel", "--hold-ordinary"].contains(args[1]) else { exit(1) }
        let app = NSApplication.shared
        if args[1] == "--panel" { app.setActivationPolicy(.accessory) }
        let fixture = Fixture(exchange: exchange, mode: args[1])
        app.delegate = fixture
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if mode == "--panel" {
            Task {
                let passed = await observePanel()
                print("panel.passed=\(passed)")
                exit(passed ? 0 : 1)
            }
            return
        }
        window.isReleasedWhenClosed = false
        window.title = "AppShare keyboard fixture"
        window.center()
        secure.isEditable = true
        plain.isEditable = true
        window.contentView?.addSubview(secure)
        window.contentView?.addSubview(plain)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        Task { @MainActor in
            for _ in 0..<30 {
                if NSApp.isActive && window.isKeyWindow { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            let passed: Bool
            if mode == "--hold-ordinary" { passed = await holdOrdinary() }
            else { passed = await observe() }
            window.close()
            print("passed=\(passed)")
            exit(passed ? 0 : 1)
        }
    }

    private func holdOrdinary() async -> Bool {
        guard NSApp.isActive, window.isKeyWindow, window.makeFirstResponder(plain), plain.currentEditor() != nil,
              !IsSecureEventInputEnabled(), (try? exchange.mark("suite-ready")) != nil else { return false }
        return await exchange.awaitMark("suite-done", attempts: 18_000) != nil
    }

    private func observePanel() async -> Bool {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 220, height: 80),
                            styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.center()
        let field = NSTextField(frame: NSRect(x: 12, y: 25, width: 196, height: 26))
        field.isEditable = true
        panel.contentView?.addSubview(field)
        guard Self.hidIdle else { print("panel.idle=false"); return false }
        panel.makeKeyAndOrderFront(nil)
        guard panel.makeFirstResponder(field) else { print("panel.firstResponder=false"); return false }
        for _ in 0..<30 {
            if panel.isKeyWindow { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard panel.isKeyWindow, field.currentEditor() != nil,
              (try? exchange.mark("panel-ready")) != nil else {
            print("panel.key=\(panel.isKeyWindow) editor=\(field.currentEditor() != nil) active=\(NSApp.isActive)")
            return false
        }
        let finished = await exchange.awaitMark("panel-done") != nil
        let untouched = panel.isKeyWindow && field.currentEditor()?.string.isEmpty == true
        panel.close()
        return finished && untouched
    }

    private func observe() async -> Bool {
        var passed = true
        for (index, step) in Step.steps.enumerated() {
            let name = step.protected ? "secure" : "plain"
            let field = step.protected ? secure : plain
            guard NSApp.isActive, window.isKeyWindow, window.makeFirstResponder(field),
                  let editor = field.currentEditor() else {
                print("\(name).focus=false")
                return false
            }
            editor.string = step.initial
            editor.selectedRange = NSRange(location: editor.string.utf16.count, length: 0)
            guard (try? exchange.mark("ready-\(index)")) != nil,
                  let counters = await exchange.awaitMark("posted-\(index)") else {
                print("\(name).posted=false")
                return false
            }
            try? await Task.sleep(for: .milliseconds(150))
            let expectedCounters = step.refuses ? "0 1" : "1 0"
            let expectedText = step.refuses ? "" : step.text ?? ""
            let matched = NSApp.isActive && window.isKeyWindow && field.currentEditor() === editor
                && counters == expectedCounters && editor.string == expectedText
            print("\(name).\(step.refuses ? "nonASCIIRefused" : step.label)=\(matched)")
            if !matched { print("posted-and-unsupported=\(counters)") }
            editor.string = ""
            passed = passed && matched
        }
        guard passed, await exchange.awaitMark("overlay-baseline") != nil,
              Self.hidIdle, NSApp.isActive, window.isKeyWindow else { return false }
        menu.addItem(withTitle: "Fixture menu item", action: nil, keyEquivalent: "")
        let done = exchange.directory.appendingPathComponent("menu-done")
        let deadline = ProcessInfo.processInfo.systemUptime + 8
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            if FileManager.default.fileExists(atPath: done.path) || ProcessInfo.processInfo.systemUptime >= deadline {
                MainActor.assumeIsolated { self?.menu.cancelTracking() }
            }
        }
        RunLoop.main.add(timer, forMode: .eventTracking)
        menu.popUp(positioning: nil, at: NSPoint(x: 40, y: 60), in: window.contentView)
        timer.invalidate()
        guard FileManager.default.fileExists(atPath: done.path), Self.hidIdle else { return false }
        let panel = Process()
        panel.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        let panelBundle = exchange.directory.appendingPathComponent("ScopedKeyboardPanel.app")
        let panelResult = exchange.directory.appendingPathComponent("panel-result")
        panel.arguments = ["-W", "-g", "-n", panelBundle.path, "--stdout", panelResult.path,
                           "--args", "--panel", exchange.directory.path]
        guard (try? panel.run()) != nil else { return false }
        let finished = await exchange.awaitMark("panel-done") != nil
        panel.waitUntilExit()
        return finished && panel.terminationStatus == 0
    }

    private static var hidIdle: Bool {
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .mouseMoved, .leftMouseDown, .leftMouseUp,
                                    .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp, .scrollWheel,
                                    .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        return types.allSatisfy { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) >= 3 }
    }

    private static func fixturePID(_ exchange: Exchange) -> pid_t? {
        let bundle = exchange.directory.appendingPathComponent("ScopedKeyboardFixture.app").resolvingSymlinksInPath()
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.bundleURL?.resolvingSymlinksInPath().path == bundle.path else { return nil }
        return app.processIdentifier
    }

    private static func element(_ node: AXUIElement, _ name: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementSetMessagingTimeout(node, 0.025) == .success,
              AXUIElementCopyAttributeValue(node, name as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(value, to: AXUIElement.self)
    }

    private static func drive(_ exchange: Exchange) async -> Bool {
        guard CGPreflightPostEventAccess(), AXIsProcessTrusted() else {
            print("driver.permissions=false")
            return false
        }
        var fixture: pid_t?
        for (index, step) in Step.steps.enumerated() {
            guard await exchange.awaitMark("ready-\(index)") != nil else { return false }
            guard let pid = fixturePID(exchange), fixture == nil || fixture == pid else {
                print("driver.frontmost=false")
                return false
            }
            fixture = pid
            let axApp = AXUIElementCreateApplication(pid)
            guard let window = element(axApp, kAXFocusedWindowAttribute), let focus = element(axApp, kAXFocusedUIElementAttribute) else {
                print("driver.axFocus=false")
                return false
            }
            func ready() -> Bool {
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                      element(axApp, kAXFocusedWindowAttribute) == window, element(axApp, kAXFocusedUIElementAttribute) == focus,
                      ScopedKeyboardDelivery.allowsSystemFocus(app: pid, focusedPID: pid, focused: focus, read: element) else {
                    return false
                }
                let enabled = IsSecureEventInputEnabled()
                return enabled == step.protected && ScopedKeyboardDelivery.allowsSecureInput(enabled: enabled,
                    owner: enabled ? ScopedKeyboardDelivery.consoleSecureInputOwner() : nil, app: pid, focused: pid,
                    eligibleOwner: ScopedKeyboardDelivery.eligibleOwner)
            }

            for _ in 0..<50 {
                if hidIdle && ready() { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard hidIdle, ready() else {
                print("driver.idle=\(hidIdle) focus=\(ready()) secureEventInput=\(IsSecureEventInputEnabled()) ownerMatches=\(ScopedKeyboardDelivery.consoleSecureInputOwner() == pid)")
                return false
            }
            let input = step.text.map(InputEvent.text) ?? .key(hidUsage: 0x2a, down: true, modifiers: 0)
            let result = ScopedKeyboardDelivery.post(input, to: pid, layoutOnly: step.protected, ready: ready)
            guard (try? exchange.mark("posted-\(index)", "\(result.posted) \(result.unsupported)")) != nil else { return false }
        }
        guard let pid = fixture else { return false }
        return await driveOverlays(exchange, pid: pid)
    }

    private static func driveOverlays(_ exchange: Exchange, pid: pid_t) async -> Bool {
        let axApp = AXUIElementCreateApplication(pid)
        for _ in 0..<50 {
            if hidIdle { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        let atRest = ScopedKeyboardDelivery.visibleMenuWindowCount()
        print("overlay.atRestCount=\(atRest ?? -1)")
        guard hidIdle, atRest == 0, fixturePID(exchange) == pid,
              let window = element(axApp, kAXFocusedWindowAttribute), let focus = element(axApp, kAXFocusedUIElementAttribute),
              ScopedKeyboardDelivery.allowsSystemFocus(app: pid, focusedPID: pid, focused: focus, read: element),
              (try? exchange.mark("overlay-baseline")) != nil else { return false }

        func refuses(_ name: String) -> Bool {
            guard hidIdle else { print("\(name).idle=false"); return false }
            let frontmost = fixturePID(exchange) == pid
            let appFocusMatches = element(axApp, kAXFocusedWindowAttribute) == window && element(axApp, kAXFocusedUIElementAttribute) == focus
            let overlays = ScopedKeyboardDelivery.visibleMenuWindowCount()
            var edges = 0
            var focusAllowed: Bool?
            let result = ScopedKeyboardDelivery.post(.key(hidUsage: 0x2a, down: true, modifiers: 0), to: pid, layoutOnly: true,
                emit: { _, _ in edges += 1 }) {
                    let allowed = ScopedKeyboardDelivery.allowsSystemFocus(app: pid, focusedPID: pid, focused: focus, read: element)
                    focusAllowed = allowed
                    return allowed
                }
            print("\(name).frontmost=\(frontmost) appFocusMatches=\(appFocusMatches) overlayCount=\(overlays ?? -1) focusRefused=\(focusAllowed == false) posted=\(result.posted) edges=\(edges)")
            return frontmost && focusAllowed == false && result.posted == 0 && edges == 0
                && (name == "menu" ? (overlays ?? 0) > 0 : appFocusMatches && overlays == 0)
        }

        for _ in 0..<50 {
            if (ScopedKeyboardDelivery.visibleMenuWindowCount() ?? 0) > 0 { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        let menuRefused = refuses("menu")
        guard (try? exchange.mark("menu-done")) != nil else { return false }
        guard await exchange.awaitMark("panel-ready") != nil else { print("panel.ready=false"); return false }
        let panelRefused = refuses("panel")
        guard (try? exchange.mark("panel-done")) != nil else { return false }
        return menuRefused && panelRefused
    }
}
