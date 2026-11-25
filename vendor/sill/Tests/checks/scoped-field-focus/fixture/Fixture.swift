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

    func awaitMark(_ name: String) async -> String? {
        let file = directory.appendingPathComponent(name)
        for _ in 0..<120 {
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
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 140),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
    private let secure = NSSecureTextField(frame: NSRect(x: 20, y: 82, width: 280, height: 26))
    private let plain = NSTextField(frame: NSRect(x: 20, y: 32, width: 280, height: 26))

    private init(exchange: Exchange) { self.exchange = exchange }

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
        if args[1] == "--post" { exit(await drive(exchange) ? 0 : 1) }
        guard args[1] == "--observe" else { exit(1) }
        let app = NSApplication.shared
        let fixture = Fixture(exchange: exchange)
        app.delegate = fixture
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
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
            let passed = await observe()
            window.close()
            print("passed=\(passed)")
            exit(passed ? 0 : 1)
        }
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
        return passed
    }

    private static var hidIdle: Bool {
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .mouseMoved, .leftMouseDown, .leftMouseUp,
                                    .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp, .scrollWheel,
                                    .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        return types.allSatisfy { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) >= 3 }
    }

    private static func drive(_ exchange: Exchange) async -> Bool {
        guard CGPreflightPostEventAccess(), AXIsProcessTrusted() else {
            print("driver.permissions=false")
            return false
        }
        let bundle = exchange.directory.appendingPathComponent("ScopedKeyboardFixture.app").resolvingSymlinksInPath()
        for (index, step) in Step.steps.enumerated() {
            guard await exchange.awaitMark("ready-\(index)") != nil else { return false }
            guard let app = NSWorkspace.shared.frontmostApplication, app.bundleURL?.resolvingSymlinksInPath().path == bundle.path else {
                print("driver.frontmost=false")
                return false
            }
            let pid = app.processIdentifier
            let axApp = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(axApp, 0.025)

            func element(_ name: String) -> AXUIElement? {
                var value: CFTypeRef?
                guard AXUIElementCopyAttributeValue(axApp, name as CFString, &value) == .success,
                      let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
                return unsafeBitCast(value, to: AXUIElement.self)
            }

            guard let window = element(kAXFocusedWindowAttribute), let focus = element(kAXFocusedUIElementAttribute) else {
                print("driver.axFocus=false")
                return false
            }
            func ready() -> Bool {
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                      element(kAXFocusedWindowAttribute) == window, element(kAXFocusedUIElementAttribute) == focus else {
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
        return true
    }
}
