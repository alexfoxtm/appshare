import Foundation

typealias Policy = AgentAppReveal
var passed = 0
var failed = 0

@MainActor func check(_ name: String, _ condition: Bool) {
    if condition {
        passed += 1
    } else {
        failed += 1
        print("FAIL \(name)")
    }
}

func item(_ title: String, enabled: Bool = true, children: Bool = false, marked: Bool = false,
          isMenuItem: Bool = true) -> Policy.Command {
    .init(title: title, isMenuItem: isMenuItem, enabled: enabled, hasChildren: children, hasMark: marked)
}

let app = "Réseau"
let open = item("Open Réseau")
let show = item("  sHoW  RÉSEAU   Window ")
let rejected = [
    item("Quit Réseau"), item("About Réseau"), item("Preferences"), item("Open at Login"),
    item("Show in Menu Bar"), item("Show Dock Icon"), item("Open Réseau…"), item("Show Réseau Preferences"),
    item("Open Réseau..."), item("Open Réseau Website"), item("Show Réseau in Menu Bar"), item("Open Réseau at Login"),
    item("Open Reseau"), item("Open Réseau", marked: true), item("Open Réseau", enabled: false),
    item("Open Réseau", children: true), item("Open Réseau", isMenuItem: false),
]
check("one eligible command among rejected entries", Policy.commandIndex(in: rejected + [open], app: app) == rejected.count)
check("no eligible command", Policy.commandIndex(in: [], app: app) == nil)
check("multiple eligible commands", Policy.commandIndex(in: [open, show], app: app) == nil)
check("localized name and normalized case and spacing", Policy.commandIndex(in: [show], app: app) == 0)
check("explicit main-window command", Policy.commandIndex(in: [item("Open Main Window")], app: app) == 0)
check("a toggle title stays excluded even if it exactly matches the app name",
      Policy.commandIndex(in: [item("Open at Login")], app: "At Login") == nil)
for (index, command) in rejected.enumerated() {
    check("reject entry \(index) \(command.title)", Policy.commandIndex(in: [command], app: app) == nil)
}

check("main window accepted with no app name", Policy.isWindowCommand("Open Main Window", app: ""))
check("bare verb rejected with no app name", !Policy.isWindowCommand("Open ", app: ""))

typealias Look = Policy.Look<Int, Int>

struct Scenario {
    var bundle = "test.agent"
    var trusted = true
    var secure = false
    var current = true
    var windowless = true
    var commands = [open]
    var dispatchedReopen = true
    var revealAllowed = true
    var waitChoice: Policy.Step?
    var existingWindow = false
    var lookupNote: String?
}

@MainActor func run(_ scenario: Scenario) async -> (choice: Int?, note: String?, events: [String]) {
    var events: [String] = []
    let result: (Int?, String?) = await Policy.resolve(first: Policy.firstStep(bundleID: scenario.bundle), budget: nil,
                                                      now: { 0 }, allowed: { scenario.revealAllowed }, unavailable: {
        events.append("message")
        return Policy.unavailable(bundleID: scenario.bundle, app: app, appPick: true)
    }) { step in
        if step == .statusMenu {
            events.append("check AX")
            guard Policy.canTryStatusMenu(trusted: scenario.trusted, secureInput: scenario.secure,
                                         sameLaunch: scenario.current, windowless: scenario.windowless),
                  let index = Policy.commandIndex(in: scenario.commands, app: app)
            else { return false }
            events.append("press \(scenario.commands[index].title)")
        } else {
            events.append("\(step)")
        }
        return step != .reopen || scenario.dispatchedReopen
    } wait: { step, _, _ -> Look in
        events.append("wait \(step)")
        return Look(choice: step == scenario.waitChoice ? 1 : nil, hasWindow: scenario.existingWindow, note: scenario.lookupNote)
    }
    return (result.0, result.1, events)
}

let genericNote = "On your Mac, open Réseau from its menu bar icon, then try again."
let starts = ["reopen", "wait reopen"]
let presses = starts + ["check AX", "press Open Réseau", "wait statusMenu"]
let denied = await run(.init())
check("exhaust both waits before the generic note",
      denied.choice == nil && denied.note == genericNote && denied.events == presses + ["message"])
let reopened = await run(.init(waitChoice: .reopen))
check("window after reopen stops before AX", reopened.choice == 1 && reopened.note == nil && reopened.events == starts)
let opened = await run(.init(waitChoice: .statusMenu))
check("window after status command succeeds", opened.choice == 1 && opened.note == nil && opened.events == presses)
let missedReopen = await run(.init(dispatchedReopen: false, waitChoice: .statusMenu))
check("failed reopen dispatch still allows the bounded fallback",
      missedReopen.choice == 1 && missedReopen.events == ["reopen", "check AX", "press Open Réseau", "wait statusMenu"])
let noLongerAllowed = await run(.init(revealAllowed: false))
check("cancelled reveal dispatches nothing", noLongerAllowed.events == ["message"])
let lookupFailed = await run(.init(lookupNote: "Lookup failed."))
check("a failed lookup stays a lookup failure", lookupFailed.note == "Lookup failed." && lookupFailed.events == starts)
let existing = await run(.init(existingWindow: true))
check("a known existing window prevents AX", existing.note == genericNote && existing.events == starts + ["message"])

for (name, scenario) in [
    ("untrusted", Scenario(trusted: false)),
    ("secure input", Scenario(secure: true)),
    ("different launch", Scenario(current: false)),
    ("window present on recheck", Scenario(windowless: false)),
    ("ambiguous", Scenario(commands: [open, show])),
    ("no match", Scenario(commands: [])),
] {
    let result = await run(scenario)
    check(name, result.choice == nil && result.note == genericNote && result.events == starts + ["check AX", "message"])
}

let finder = await run(.init(bundle: "com.apple.finder"))
check("Finder uses its own action, wait and note",
      finder.events == ["finder", "wait finder", "message"]
        && finder.note == "On your Mac, open a Finder window, then try again.")
let textEdit = await run(.init(bundle: "com.apple.TextEdit", waitChoice: .textEdit))
check("TextEdit uses its own action and wait",
      textEdit.events == ["textEdit", "wait textEdit"] && textEdit.choice == 1)
let tailscale = await run(.init(bundle: "io.tailscale.ipn.macsys"))
check("Tailscale uses generic actions and keeps its note",
      tailscale.events == presses + ["message"]
        && tailscale.note == "On your Mac, choose Open Tailscale from the Tailscale menu bar icon, then try again.")
check("minimized pick keeps its unavailable note",
      Policy.unavailable(bundleID: "test.agent", app: app, appPick: false) == "Réseau has no window that can be shared.")

typealias Window = (id: UInt32, window: CatalogWindows.Window, isOnScreen: Bool)

func window(_ id: UInt32 = 1, title: String = "Réseau", onScreen: Bool) -> Window {
    (id, .init(title: title, appName: app, bundleID: "test.agent", pid: 42,
               layer: 0, width: 400, height: 300), onScreen)
}

let offScreen = window(onScreen: false)
let onScreen = window(onScreen: true)
let helper = window(2, title: "LayerProbeParent", onScreen: true)
let visible = Policy.visibleIDs(in: [offScreen, helper], ownPID: 99)
check("ordered-out named window and helper do not block the menu",
      Policy.canOpenWindow(hasAXWindows: false, visibleIDs: visible))
check("real visible window blocks the menu",
      !Policy.canOpenWindow(hasAXWindows: false, visibleIDs: Policy.visibleIDs(in: [offScreen, helper, onScreen], ownPID: 99)))
check("minimized or other-space AX window and incomplete AX read block the menu",
      !Policy.canOpenWindow(hasAXWindows: true, visibleIDs: visible)
        && !Policy.canOpenWindow(hasAXWindows: nil, visibleIDs: visible)
        && !Policy.canOpenWindow(hasAXWindows: false, visibleIDs: nil))

@MainActor func appeared(_ stepThatShowsWindow: Policy.Step, late: Bool = false) async -> Policy.Step? {
    var chosenAt: Policy.Step?
    let prior = Policy.visibleIDs(in: late ? [] : [offScreen], ownPID: 99)
    let resolved: (Int?, String?) = await Policy.resolve(first: .reopen, budget: nil, previouslyVisible: prior,
                                                        now: { 0 }, allowed: { true }, unavailable: { "unavailable" }) { _ in
        true
    } wait: { step, _, baseline -> Look in
        let ids = Policy.visibleIDs(in: [step == stepThatShowsWindow ? onScreen : offScreen], ownPID: 99)
        let choice = Policy.newlyVisibleIDs(ids, after: baseline).first.map(Int.init)
        if choice != nil { chosenAt = step }
        return Look(choice: choice, hasWindow: !ids.isEmpty, onScreenIDs: ids)
    }
    return resolved.0 == 1 ? chosenAt : nil
}

check("reopen accepts an ordered-in retained window", await appeared(.reopen) == .reopen)
check("status command accepts an ordered-in retained window", await appeared(.statusMenu) == .statusMenu)
check("status command accepts window allocated off-screen during reopen",
      await appeared(.statusMenu, late: true) == .statusMenu)

var stillRunning = true
var exitLookups = 0
let afterQuit: (Int?, String?) = await Policy.resolve(first: .reopen, budget: nil, now: { 0 },
                                                     allowed: { stillRunning },
                                                     unavailable: { stillRunning ? "unavailable" : "gone" }) { _ in
    stillRunning = false
    return true
} wait: { _, end, _ -> Look in
    await Policy.poll(until: end, probeTimeout: 3, now: { 0 }, current: { stillRunning }, pause: { _ in }) { _ in
        exitLookups += 1
        return Look(note: "unavailable")
    }
}
check("zero polls after the app quits yield gone", exitLookups == 0 && afterQuit.1 == "gone")

let firstBudget = Policy.Budget(pickExpires: 120, switchingWindow: false)
let switchBudget = Policy.Budget(pickExpires: 120, switchingWindow: true)
check("cutoffs leave the original ticket's grant and handoff budgets",
      firstBudget.deadline == 108.5 && switchBudget.deadline == 107.5)
var clock = firstBudget.deadline - 0.5
var actions: [Policy.Step] = []
var timeouts: [TimeInterval] = []
let clipped: (Int?, String?) = await Policy.resolve(first: .reopen, budget: firstBudget, now: { clock },
                                                   allowed: { true }, unavailable: { "unavailable" }) { step in
    actions.append(step)
    return true
} wait: { _, end, _ -> Look in
    await Policy.poll(until: end, probeTimeout: 3, now: { clock }, current: { true }, pause: { clock += $0 }) { timeout in
        timeouts.append(timeout)
        clock += timeout
        return Look()
    }
}
check("the cumulative cutoff clips the probe and skips status inspection",
      actions == [.reopen] && timeouts == [0.5] && clock == firstBudget.deadline && clipped.0 == nil)

clock = switchBudget.deadline - 1.25
actions = []
timeouts = []
let early: (Int?, String?) = await Policy.resolve(first: .reopen, budget: switchBudget, now: { clock },
                                                 allowed: { true }, unavailable: { "unavailable" }) { step in
    actions.append(step)
    if step == .statusMenu { clock += 1 }
    return step == .statusMenu
} wait: { _, end, _ -> Look in
    await Policy.poll(until: end, probeTimeout: 3, now: { clock }, current: { true }, pause: { clock += $0 }) { timeout in
        timeouts.append(timeout)
        clock += 0.05
        return Look(choice: 1)
    }
}
check("a choice returns immediately inside a clipped status wait",
      actions == [.reopen, .statusMenu] && timeouts == [0.25] && early.0 == 1
        && clock < switchBudget.deadline)

print("\(passed) of \(passed + failed) cases passed")
exit(failed == 0 ? 0 : 1)
