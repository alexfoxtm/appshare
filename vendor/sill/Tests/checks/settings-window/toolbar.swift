import AppKit
import SwiftUI

// Stand-ins keep this check away from the host, stored settings, permissions and accounts.
final class AppModel {
    static var isAppShare = true
    let settings = Settings()
    var visibleSettingsTab: SettingsTab?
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
                        .font(.footnote).foregroundStyle(.secondary)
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
                    Text("AppShare Microphone is ready.").font(.footnote).foregroundStyle(.secondary)
                    Toggle("Use as the shared app’s default input", isOn: .constant(true))
                }
                Section("Terminal") { Toggle("Allow Terminal on paired devices", isOn: .constant(false)) }
            } else {
                Section { Text(tab.title) }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .controlSize(.regular)
        .tint(AppShareAppearance.control)
        .frame(width: AppModel.isAppShare ? SettingsTabController.compactWidth : 520)
    }
}

enum AppShareAppearance {
    static let ink = Color.white
    static let secondary = Color(white: 0.75)
    static let canvas = Color.black
    static let surface = Color(white: 0.125)
    static let control = Color(white: 0.19)
}

@MainActor
func directoryFixture(_ tabs: SettingsTabController, window: NSWindow, suffix: String = "") {
    let directory = tabs.visibleController
    guard tabs.showingDirectory, tabs.visibleTab == nil, directory?.parent === tabs,
          tabs.children.count == 1, window.toolbar == nil else {
        print("FAIL: the Settings directory must be the only pane and have no toolbar")
        exit(1)
    }
    if let output = ProcessInfo.processInfo.environment["SETTINGS_DIRECTORY_SHOT"],
       let view = window.contentView?.superview, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
        view.cacheDisplay(in: view.bounds, to: rep)
        let url = URL(fileURLWithPath: output).deletingPathExtension().appendingPathExtension(suffix + "png")
        try! rep.representation(using: .png, properties: [:])!.write(to: url)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
MainActor.assumeIsolated {
    for appShare in [true, false] {
        AppModel.isAppShare = appShare
        let model = AppModel()
        let tabs = SettingsTabController(model: model)
        let window = NSWindow(contentViewController: tabs.windowContentController)
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.appearance = NSAppearance(named: .darkAqua)
        if appShare { window.title = "AppShare Settings" }
        if appShare {
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
            directoryFixture(tabs, window: window)
        }
        for tab in SettingsTab.shown {
            tabs.select(tab)
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
            guard tabs.current == tab else {
                print("FAIL: selected \(tab.title) did not become current")
                exit(1)
            }
            if appShare {
                let item = tabs.tabViewItems[tabs.selectedTabViewItemIndex]
                guard window.toolbar == nil, let pane = item.viewController,
                      pane.view.isDescendant(of: tabs.view), pane.parent === tabs,
                      tabs.visibleTab == tab, tabs.children.count == 1 else {
                    print("FAIL: \(tab.title) must replace the directory and use the full window")
                    exit(1)
                }
            } else {
                let visible = window.toolbar?.visibleItems?.map(\.label) ?? []
                guard visible == SettingsTab.shown.map(\.title) else {
                    print("FAIL: legacy toolbar shows \(visible)")
                    exit(1)
                }
            }
            if let output = ProcessInfo.processInfo.environment["SETTINGS_TOOLBAR_SHOT"],
               appShare, tab == .general, let view = window.contentView?.superview,
               let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: output))
            }
        }
        if appShare {
            let cap = tabs.view.heightAnchor.constraint(lessThanOrEqualToConstant: 400)
            cap.priority = .defaultHigh
            cap.isActive = true
            window.setContentSize(NSSize(width: SettingsTabController.compactWidth, height: 400))
            tabs.showDirectory()
            window.layoutIfNeeded()
            directoryFixture(tabs, window: window, suffix: "short.")
            guard tabs.view.bounds.height <= 400.5 else {
                print("FAIL: short Settings must keep the directory inside the window")
                exit(1)
            }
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
        print("settings-window: \(appShare ? "AppShare directory" : "Sill toolbar") shows all \(SettingsTab.shown.count) destinations")
    }
}
