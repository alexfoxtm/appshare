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

struct Scenario {
    var bundle = "test.agent"
    var trusted = true
    var secure = false
    var current = true
    var windowless = true
    var commands = [open]
    var dispatchedReopen = true
    var waitChoice: Policy.Step?
    var existingWindow = false
    var lookupNote: String?
}

@MainActor func run(_ scenario: Scenario) async -> (choice: Int?, note: String?, events: [String]) {
    var events: [String] = []
    let result: (Int?, String?) = await Policy.resolve(first: Policy.firstStep(bundleID: scenario.bundle), unavailable: {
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
    } wait: { step in
        events.append("wait \(step)")
        return (step == scenario.waitChoice ? 1 : nil, scenario.existingWindow, scenario.lookupNote)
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
      missedReopen.choice == 1 && missedReopen.events == presses)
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

print("\(passed) of \(passed + failed) cases passed")
exit(failed == 0 ? 0 : 1)
