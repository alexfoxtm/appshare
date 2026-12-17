// RunningApps: a regular app macOS lists with pid -1 is one Running row, and the window of a
// helper whose bundle id extends that app's is a choice of that row.
import Foundation

if let path = ProcessInfo.processInfo.environment["APPSHARE_RECORDED_PICKER_OFFER"] {
    try writeRecordedPickerOffer(to: URL(fileURLWithPath: path))
    exit(0)
}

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
            onScreen: Bool = true, launched: WindowOwnerLaunch? = nil) -> RunningApps.Window {
    RunningApps.Window(windowID: id, pid: pid, bundleID: bundle, appName: app ?? title, title: title,
                       isOnScreen: onScreen, launched: launched)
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
    window(2, pid: 1703, bundle: "com.anthropic.claudefordesktop.helper", title: "Chat", app: "Claude Helper", launched: launch),
    window(1, pid: 20, bundle: "com.apple.Notes", title: "Note", app: "Notes"),
    window(11, pid: 21, bundle: "com.apple.Notes", title: "Old note", app: "Notes"),
    window(7, pid: 12, bundle: "com.example.app.plugin.helper", title: "Plugin tools", app: "Plugin Helper", launched: launch),
    window(3, pid: 99, bundle: "com.example.ghost.helper", title: "Ghost", app: "Ghost Helper", launched: launch),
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
let claudeChoice = claudeRow?.sources.first
check(claudeChoice?.kind == .window && claudeChoice?.title == "Chat" && claudeChoice?.pid == 1703
      && claudeChoice?.launched == launch
      && claudeChoice?.ownerBundleID == "com.anthropic.claudefordesktop.helper"
      && claudeChoice?.bundleID == "com.anthropic.claudefordesktop",
      "the helper window keeps its process and stays a choice of the regular app")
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

let notesMinimized = window(14, pid: 20, bundle: "com.apple.Notes", title: "Minimized note", onScreen: false)
let helperOffScreen = window(13, pid: 1704, bundle: "com.anthropic.claudefordesktop.helper", title: "Docked",
                            app: "Claude Helper", onScreen: false, launched: launch)
let minimizedSources = RunningApps.sources(apps: [claude, helper, notes],
                                          windows: [windows[0], notesMinimized, helperOffScreen],
                                          ownPID: ownPID, ownBundleID: ownBundle,
                                          windowStates: { app in
                                              app.pid == 20 ? ["Minimized note": true, "Docked": true] : ["Docked": true]
                                          })
check(minimizedSources.contains { $0.kind == .minimized && $0.title == "Minimized note" && $0.pid == 20 },
      "the app's own minimized window stays a choice")
check(!minimizedSources.contains { $0.kind == .minimized && $0.title == "Docked" },
      "an off-screen helper window is not one of the app's minimized windows")

let otherSpace = RunningApps.Window(windowID: 19, pid: notes.pid, bundleID: notes.bundleID,
                                   appName: notes.name, title: "Other desktop", isOnScreen: false,
                                   launched: launch, intersectsDisplay: true)
let detached = window(18, pid: notes.pid, bundle: notes.bundleID, title: "Detached", onScreen: false)
let offscreenChoices = RunningApps.sources(apps: [notes],
    windows: [otherSpace, detached, notesMinimized], ownPID: ownPID,
    windowStates: { _ in ["Minimized note": true, "Other desktop": false, "Detached": false] })
check(offscreenChoices.map(\.windowID) == [19, 14] && offscreenChoices.map(\.kind) == [.offscreen, .minimized],
      "enumerates exact open off-screen windows and omits a detached window")
let retained = RunningApps.sources(apps: [notes], windows: [otherSpace], ownPID: ownPID,
                                   windowStates: { _ in ["Another window": false] })
check(retained.count == 1 && retained.first?.kind == .app(hidden: false),
      "a retained surface cannot replace the app row when Accessibility answers for the app")
let unverified = RunningApps.Window(windowID: 20, pid: notes.pid, bundleID: notes.bundleID,
                                    appName: notes.name, title: "Unverified", isOnScreen: false,
                                    launched: launch, intersectsDisplay: true)
let untitled = window(22, pid: notes.pid, bundle: notes.bundleID, title: "", onScreen: false)
let unverifiedSources = RunningApps.sources(apps: [notes], windows: [unverified, untitled], ownPID: ownPID)
check(unverifiedSources.map(\.windowID) == [20] && unverifiedSources.first?.kind == .offscreen,
      "with no Accessibility answer, a titled off-screen window is still listed, and an untitled surface is not")

let ended = RunningApps.sources(apps: [notes], windows: [notesMinimized], ownPID: ownPID,
                               windowStates: { _ in nil })
check(ended.isEmpty, "an app whose launch identity changed during the minimized lookup is left out")

let live = app("com.example.both", "Both", pid: 81)
let shadow = app("com.example.both", "Both", pid: -1)
let shadowAgain = app("COM.EXAMPLE.BOTH", "Both", pid: -1)
check(RunningApps.listed(apps: [live, shadow, shadowAgain], ownPID: ownPID).map(\.pid) == [81],
      "a pid -1 entry is dropped when that bundle has a live process")
let only = app("com.example.only", "Only", pid: -1)
check(RunningApps.listed(apps: [only, app("com.example.only", "Only", pid: -1)], ownPID: ownPID).count == 1,
      "one pid -1 row for a bundle")
check(RunningApps.listed(apps: [app("com.example.zero", "Zero", pid: 0)], ownPID: ownPID).isEmpty,
      "pid 0 is not listed as an app with no process id")
check(RunningApps.listed(apps: [app("", "Tool", pid: 55)], ownPID: ownPID).map(\.pid) == [55],
      "a regular app with a positive pid and no bundle id stays")
check(RunningApps.listed(apps: [app("Dev.AppShare.Mac", "AppShare", pid: 70)], ownPID: ownPID,
                        ownBundleID: "dev.appshare.mac").isEmpty,
      "AppShare's own bundle matches without regard to case")

let mixed = app("Com.Example.Dup", "Dup", pid: 70)
let mixedOther = app("com.example.dup", "dup", pid: 71)
let mixedHelper = window(30, pid: 80, bundle: "com.example.dup.helper", title: "Helper", launched: launch)
let mixedSources = RunningApps.sources(apps: [mixed, mixedOther], windows: [mixedHelper], ownPID: ownPID)
check(!mixedSources.contains { $0.windowID == 30 },
      "two copies of one bundle do not each take the helper window")

let claudeApp = WindowPickerBroker.Source(windowID: 0, pid: -1,
                                         launched: .launchServices(Date(timeIntervalSince1970: 0)),
                                         app: "Claude", title: "", bundleID: "com.anthropic.claudefordesktop",
                                         kind: .app(hidden: false))
let ghostApp = WindowPickerBroker.Source(windowID: 0, pid: -1,
                                        launched: .launchServices(Date(timeIntervalSince1970: 0)),
                                        app: "Ghost", title: "", bundleID: "com.example.ghost",
                                        kind: .app(hidden: false))
let zeroApp = WindowPickerBroker.Source(windowID: 0, pid: 0,
                                       launched: .launchServices(Date(timeIntervalSince1970: 0)),
                                       app: "Zero", title: "", bundleID: "com.example.zero",
                                       kind: .app(hidden: false))
check(WindowPickerBroker.iconKey(for: claudeApp) == .bundle("com.anthropic.claudefordesktop")
      && WindowPickerBroker.iconKey(for: ghostApp) == .bundle("com.example.ghost")
      && WindowPickerBroker.iconKey(for: claudeApp) != WindowPickerBroker.iconKey(for: ghostApp),
      "two apps with pid -1 do not share an icon key")
check(WindowPickerBroker.iconKey(for: zeroApp) == nil, "pid 0 does not use the no-process icon key")
if let notesChoice = row("com.apple.Notes")?.sources.first {
    check(WindowPickerBroker.iconKey(for: notesChoice) == .pid(20), "a positive pid keeps its own icon key")
}

let notesHelper = app("com.apple.Notes.helper", "Notes Helper", pid: 201, regular: false)
let notesWithHelper = RunningApps.sources(
    apps: [notes, notesHelper],
    windows: [
        window(1, pid: 20, bundle: "com.apple.Notes", title: "Note", app: "Notes"),
        window(15, pid: 201, bundle: "com.apple.Notes.helper", title: "Tools", app: "Notes Helper", launched: launch),
    ],
    ownPID: ownPID)
let notesArranged = WindowPickerCatalog.arrange(notesWithHelper)
let foldedChoices = notesArranged.filter { $0.ownerBundleID != nil }
check(notesArranged.count == 2 && notesArranged.allSatisfy { $0.app == "Notes" }
      && !notesArranged.contains { $0.app.contains("(2)") }
      && foldedChoices.count == 1,
      "a positive-pid app and its folded helper stay one row")
let foldedChoice = foldedChoices.first
check(foldedChoice?.windowID == 15
      && foldedChoice?.ownerBundleID == "com.apple.Notes.helper"
      && foldedChoice.map { WindowPickerBroker.iconKey(for: $0) } == .bundle("com.apple.notes")
      && foldedChoice.map { WindowPickerBroker.iconKey(for: $0) } != .pid(201),
      "a folded helper window uses the regular app's icon key")
let notesOwn = WindowPickerBroker.Source(windowID: 1, pid: 20, launched: launch, app: "Notes", title: "Note",
                                        bundleID: "com.apple.Notes")
let notesOther = WindowPickerBroker.Source(windowID: 11, pid: 21, launched: launch, app: "Notes", title: "Old note",
                                          bundleID: "com.apple.Notes")
let foldedCase = WindowPickerBroker.Source(windowID: 16, pid: 202, launched: launch, app: "Notes", title: "Tools",
                                          bundleID: "COM.APPLE.NOTES", ownerBundleID: "com.apple.notes.helper")
check(notesOwn.sameInstance(foldedCase) && foldedCase.sameInstance(notesOwn),
      "a folded helper matches the app bundle without regard to case")
check(!notesOwn.sameInstance(notesOther) && !notesOther.sameInstance(notesOwn),
      "two positive-pid windows that are not a folded helper of each other stay separate")

let nameless = app("", "Tool", pid: 55)
let dotted = window(90, pid: 91, bundle: ".helper", title: "Dot")
check(RunningApps.ownerBundle(of: dotted, listed: [nameless]) == nil,
      "an empty listed bundle does not own a window bundle that starts with a dot")
check(RunningApps.ownerBundle(of: windows[0], listed: [claude, nameless]) == "com.anthropic.claudefordesktop",
      "a helper window still belongs to the app it extends")

print("\(cases - failures) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
