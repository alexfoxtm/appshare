import AppKit
import SwiftUI

// Stand-ins keep this check away from the host, stored settings, permissions and accounts.
final class AppModel {
    static var isAppShare = true
    let settings = Settings()
    var visibleSettingsTab: SettingsTab?
    var settingsWindowVisible = false
    final class Settings { var settingsTab: SettingsTab = .general }
}

struct SettingsPane: View {
    let tab: SettingsTab
    let model: AppModel
    var body: some View {
        Form {
            if tab == .general {
                Section("Startup") {
                    Toggle("Launch at login", isOn: .constant(false))
                    Toggle("Verify remote screen sign-in", isOn: .constant(true))
                    Text("Checks that AppShare can reach Apple’s Screen Sharing for remote sign-in.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    LabeledContent("Device name") { Text("AppShare on Mac Studio") }
                    Toggle("Direct wireless connection", isOn: .constant(false))
                } header: { Text("Network") } footer: {
                    Text("Connect a nearby iPhone or iPad without shared Wi-Fi. This can interrupt Wi-Fi streaming.")
                }
                Section("Clipboard") { Toggle("Share clipboard with devices", isOn: .constant(true)) }
                Section("Microphone") {
                    Toggle("Use device microphones", isOn: .constant(true))
                    Text("AppShare Microphone is ready.").font(.caption).foregroundStyle(.secondary)
                    Toggle("Use as the shared app’s default input", isOn: .constant(true))
                }
                Section("Terminal") { Toggle("Allow Terminal on paired devices", isOn: .constant(false)) }
                Section("A long section, to make the pane want more than the fixed height") {
                    ForEach(0..<12, id: \.self) { row in
                        Toggle("Row \(row)", isOn: .constant(row.isMultiple(of: 2)))
                    }
                }
            } else {
                Section { Text(tab.title) }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .controlSize(.regular)
        .tint(AppShareAppearance.control)
        .frame(width: SettingsTabController.detailWidth)
    }
}

enum AppShareAppearance {
    static let ink = Color.white
    static let secondary = Color(white: 0.75)
    static let canvas = Color.black
    static let surface = Color(white: 0.125)
    static let control = Color(white: 0.19)

    static func apply(to window: NSWindow) {
        window.appearance = NSAppearance(named: .darkAqua)
        window.titlebarAppearsTransparent = true
    }
}

// The real window controller's neighbours, kept minimal.
enum WindowPlacement {
    static func bringForward(_ window: NSWindow) { window.makeKeyAndOrderFront(nil) }
    static func showInFront(_ window: NSWindow) { window.orderFrontRegardless() }
}

enum DebugHooks {
    /// No test screen here: the window fits the real one.
    static var testScreenHeight: CGFloat? { nil }
}

enum StreamCoordinator {
    static func isSillVirtualDisplay(_ id: CGDirectDisplayID) -> Bool { false }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
MainActor.assumeIsolated {
    for appShare in [true, false] {
        AppModel.isAppShare = appShare
        let model = AppModel()
        // The production window controller, not a copy of its setup: its style mask (fixed size, no
        // resizing) and its content size are what this checks.
        let controller = SettingsWindowController(model: model)
        guard let window = controller.window,
              let tabs = window.contentViewController as? SettingsTabController else {
            print("FAIL: the Settings window controller made no Settings window")
            exit(1)
        }
        window.layoutIfNeeded()
        let want = SettingsWindowFit.contentSize
        let chrome = window.frame.height - window.contentRect(forFrameRect: window.frame).height
        let wantFrame = SettingsWindowFit.frameSize(chrome: chrome)
        guard window.styleMask == [.titled, .closable, .miniaturizable],
              !window.styleMask.contains(.resizable) else {
            print("FAIL: the Settings window's style mask is \(window.styleMask)")
            exit(1)
        }
        // Every destination shows in exactly the same fixed content, and so the same frame: no tab
        // grows the window, and the user cannot resize it.
        var seen = Set<String>()
        guard tabs.view.subviews.count == 2,
              tabs.view.subviews[0].frame.width == SettingsWindowFit.sidebarWidth else {
            print("FAIL: the sidebar is not \(SettingsWindowFit.sidebarWidth) wide beside the pane")
            exit(1)
        }
        for tab in SettingsTab.shown {
            tabs.select(tab)
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
            guard tabs.current == tab, tabs.visibleTab == tab else {
                print("FAIL: selected \(tab.title) did not become current")
                exit(1)
            }
            guard let pane = (tabs.visibleController as? NSHostingController<SettingsPane>)?.rootView,
                  pane.tab == tab else {
                print("FAIL: \(tab.title) did not mount its pane")
                exit(1)
            }
            let content = window.contentRect(forFrameRect: window.frame).size
            seen.insert("\(content.width)x\(content.height)")
            guard content == want else {
                print("FAIL: \(tab.title) shows in \(content), want the fixed \(want)")
                exit(1)
            }
            guard window.frame.size.width == wantFrame.width,
                  abs(window.frame.size.height - wantFrame.height) < 0.5 else {
                print("FAIL: \(tab.title) window \(window.frame.size), want the fixed \(wantFrame)")
                exit(1)
            }
            if let output = ProcessInfo.processInfo.environment["SETTINGS_TOOLBAR_SHOT"],
               appShare, tab == .general, let view = window.contentView?.superview,
               let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: output))
            }
        }
        guard seen == ["\(want.width)x\(want.height)"] else {
            print("FAIL: the tabs show in \(seen.sorted()), not one fixed size")
            exit(1)
        }
        if appShare {
            let cap = tabs.view.heightAnchor.constraint(lessThanOrEqualToConstant: 400)
            cap.priority = .defaultHigh
            cap.isActive = true
            window.setContentSize(NSSize(width: want.width, height: 400))
            window.layoutIfNeeded()
            for tab in SettingsTab.shown {
                tabs.select(tab)
                window.layoutIfNeeded()
                if tab == .general, let output = ProcessInfo.processInfo.environment["SETTINGS_TOOLBAR_SHOT"],
                   let view = window.contentView?.superview,
                   let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: rep)
                    let url = URL(fileURLWithPath: output).deletingPathExtension()
                        .appendingPathExtension("short.png")
                    try! rep.representation(using: .png, properties: [:])!.write(to: url)
                }
                guard tabs.current == tab, tabs.windowContentController.view.bounds.height <= 400.5 else {
                    print("FAIL: short Settings must retain a bounded pane and every destination")
                    exit(1)
                }
            }
        }
        print("settings-window: \(appShare ? "AppShare" : "Sill") \(SettingsTab.shown.count) destinations, every one in the fixed \(Int(want.width))×\(Int(want.height)) content (\(Int(wantFrame.width))×\(Int(wantFrame.height)) frame), not resizable")
    }
}
