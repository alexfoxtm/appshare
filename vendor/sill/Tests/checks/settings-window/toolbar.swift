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
        Form { Text(tab.title) }
            .frame(width: 520)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
MainActor.assumeIsolated {
    for appShare in [true, false] {
        AppModel.isAppShare = appShare
        let model = AppModel()
        let tabs = SettingsTabController(model: model)
        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.appearance = NSAppearance(named: .darkAqua)
        for tab in SettingsTab.shown {
            tabs.select(tab)
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
            let visible = window.toolbar?.visibleItems?.map(\.label) ?? []
            let expected = SettingsTab.shown.map(\.title)
            guard visible == expected, tabs.current == tab else {
                print("FAIL: \(tab.title) toolbar shows \(visible), expected \(expected)")
                exit(1)
            }
            if let output = ProcessInfo.processInfo.environment["SETTINGS_TOOLBAR_SHOT"],
               appShare, tab == .remoteAccess, let view = window.contentView?.superview,
               let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: output))
            }
        }
        print("settings-window: \(appShare ? "AppShare" : "Sill") toolbar shows all \(SettingsTab.shown.count) tabs")
    }
}
