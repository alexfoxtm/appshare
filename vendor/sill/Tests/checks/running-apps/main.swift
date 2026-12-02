// RunningApps: a regular app macOS lists with pid -1 is one Running row, and the window of a
// helper whose bundle id extends that app's is a choice of that row.
import Foundation

var failures = 0
var cases = 0
func check(_ ok: Bool, _ what: String) {
    cases += 1
    print((ok ? "ok   " : "FAIL ") + what)
    if !ok { failures += 1 }
}

let launch = WindowOwnerLaunch.launchServices(Date(timeIntervalSince1970: 50))
func app(_ bundle: String, _ name: String, pid: Int32, regular: Bool = true, hidden: Bool = false,
         scoped: Bool = false, launched: WindowOwnerLaunch? = launch) -> RunningApps.App {
    RunningApps.App(pid: pid, bundleID: bundle, name: name, isRegular: regular, isHidden: hidden,
                    isScopedOwner: scoped, launched: pid > 0 ? launched : nil)
}
func window(_ id: UInt32, pid: Int32, bundle: String?, title: String, app: String? = nil,
            onScreen: Bool = true) -> RunningApps.Window {
    RunningApps.Window(windowID: id, pid: pid, bundleID: bundle, appName: app ?? title, title: title,
                       isOnScreen: onScreen)
}

check(RunningApps.isService(bundleID: "com.apple.appkit.xpc.openAndSavePanelService"), "the open and save panel service is not an app")
check(RunningApps.isService(bundleID: "com.apple.virtualization.virtualmachine"), "the virtual machine service is not an app")
check(!RunningApps.isService(bundleID: "com.anthropic.claudefordesktop"), "a regular app's bundle is not a service")
check(RunningApps.extends("com.anthropic.claudefordesktop.helper", parent: "com.anthropic.claudefordesktop"),
      "a helper bundle extends its app")
check(!RunningApps.extends("com.anthropic.claudefordesktop", parent: "com.anthropic.claudefordesktop"),
      "an app does not extend itself")
check(!RunningApps.extends("com.example.app.plugin", parent: "com.example.other"),
      "a different bundle is not a helper")

let ownPID: Int32 = 42
let ownBundle = "dev.appshare.mac"
let claude = app("com.anthropic.claudefordesktop", "Claude", pid: -1)
let helper = app("com.anthropic.claudefordesktop.helper", "Claude Helper", pid: 1703, regular: false, scoped: true)
let notes = app("com.apple.Notes", "Notes", pid: 20)
let parent = app("com.example.app", "Parent", pid: 10)
let plugin = app("com.example.app.plugin", "Plugin", pid: 11)
let ghost = app("com.example.ghost", "Ghost", pid: -1)
let mail = app("com.apple.mail", "Mail", pid: 30, hidden: true)
let agent = app("com.example.agent", "Agent", pid: 31, regular: false, scoped: true)
let xpc = app("com.apple.appkit.xpc.openAndSavePanelService", "Open and Save Panel Service", pid: 8)
let vm = app("com.apple.virtualization.virtualmachine", "Virtual Machine Service", pid: 9)
let appShare = app(ownBundle, "AppShare", pid: 70)
let ownProcess = app("com.example.own", "Own", pid: ownPID)
let accessory = app("com.example.stray", "Stray Helper", pid: 32, regular: false)

let windows = [
    window(2, pid: 1703, bundle: "com.anthropic.claudefordesktop.helper", title: "Chat", app: "Claude Helper"),
    window(1, pid: 20, bundle: "com.apple.Notes", title: "Note", app: "Notes"),
    window(7, pid: 12, bundle: "com.example.app.plugin.helper", title: "Plugin tools", app: "Plugin Helper"),
    window(3, pid: 99, bundle: "com.example.ghost.helper", title: "Ghost", app: "Ghost Helper"),
    window(4, pid: 31, bundle: "com.example.agent", title: "Agent", app: "Agent"),
    window(5, pid: 8, bundle: "com.apple.appkit.xpc.openAndSavePanelService", title: "Open", app: "Open and Save Panel Service"),
    window(6, pid: 9, bundle: "com.apple.virtualization.virtualmachine", title: "VM", app: "Virtual Machine Service"),
    window(8, pid: 70, bundle: ownBundle, title: "AppShare", app: "AppShare"),
]

let sources = RunningApps.sources(apps: [claude, helper, notes, parent, plugin, ghost, mail, agent, xpc, vm,
                                         appShare, ownProcess, accessory],
                                  windows: windows, ownPID: ownPID, ownBundleID: ownBundle)
let arranged = WindowPickerCatalog.arrange(sources)

struct Row {
    var sources: [WindowPickerBroker.Source]
    var name: String { sources[0].app }
    var bundleID: String { sources[0].bundleID }
    var windowIDs: [UInt32] { sources.map(\.windowID) }
}
var rows: [Row] = []
for source in arranged {
    if let index = rows.firstIndex(where: { $0.sources[0].sameInstance(source) }) {
        rows[index].sources.append(source)
    } else {
        rows.append(Row(sources: [source]))
    }
}
func row(_ bundle: String) -> Row? {
    let found = rows.filter { $0.bundleID == bundle }
    return found.count == 1 ? found[0] : nil
}

let claudeRow = row("com.anthropic.claudefordesktop")
check(claudeRow?.name == "Claude" && claudeRow?.windowIDs == [2] && claudeRow?.sources.count == 1,
      "a regular app with pid -1 and a helper window is one Running row for that app")
check(claudeRow?.sources.first?.kind == .window && claudeRow?.sources.first?.title == "Chat"
      && claudeRow?.sources.first?.pid == -1,
      "the helper's on-screen window is a choice of the regular app")
check(row("com.example.ghost")?.name == "Ghost" && row("com.example.ghost")?.windowIDs == [3],
      "a second app with pid -1 is its own row")
check(row("com.apple.Notes")?.name == "Notes" && row("com.apple.Notes")?.windowIDs == [1],
      "an ordinary regular app and its window stay")
check(row("com.example.app.plugin")?.windowIDs == [7] && row("com.example.app")?.windowIDs == [0],
      "a regular app whose bundle extends another keeps its own helper window")
check(row("com.example.agent")?.windowIDs == [4], "a scoped owner that is not a helper stays")
check(row("com.apple.mail")?.sources.first?.kind == .app(hidden: true), "a hidden regular app stays one row")

let banned = ["com.anthropic.claudefordesktop.helper", "com.example.app.plugin.helper", "com.example.ghost.helper",
              "com.apple.appkit.xpc.openAndSavePanelService", "com.apple.virtualization.virtualmachine",
              ownBundle, "com.example.own", "com.example.stray"]
check(banned.allSatisfy { bundle in rows.allSatisfy { $0.bundleID != bundle } },
      "accessory helpers, panel and virtual machine services, and AppShare are not rows")
let bannedIDs: Set<UInt32> = [5, 6, 8]
check(rows.allSatisfy { bannedIDs.isDisjoint(with: $0.windowIDs) }, "those services' windows are not choices of another app")
check(rows.filter { $0.bundleID == "com.anthropic.claudefordesktop" }.count == 1
      && !rows.contains { $0.name == "Claude Helper" },
      "the helper is not a second Claude row")

print("\(cases - failures) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
