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
typealias Failure = Policy.Failure
let unavailable = Failure("unavailable", .unavailable)

func canOpenWindow(hasAXWindows: Bool?, visibleIDs: Set<UInt32>?) -> Bool {
    Policy.canOpenWindow(hasAXWindows: hasAXWindows, agentApp: true, knownWindow: nil, visibleIDs: visibleIDs)
}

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
    let result: (Int?, Failure?) = await Policy.resolve(first: Policy.firstStep(bundleID: scenario.bundle), budget: nil,
                                                      now: { 0 }, allowed: { scenario.revealAllowed }, unavailable: {
        events.append("message")
        return Failure(Policy.unavailable(bundleID: scenario.bundle, app: app, appPick: true), .unavailable)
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
        return Look(choice: step == scenario.waitChoice ? 1 : nil, hasWindow: scenario.existingWindow,
                    failure: scenario.lookupNote.map { Failure($0, .catalogFailed) })
    }
    return (result.0, result.1?.note, events)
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
      canOpenWindow(hasAXWindows: false, visibleIDs: visible))
check("real visible window blocks the menu",
      !canOpenWindow(hasAXWindows: false, visibleIDs: Policy.visibleIDs(in: [offScreen, helper, onScreen], ownPID: 99)))
check("verified document window and unknown live visibility block the menu",
      !canOpenWindow(hasAXWindows: true, visibleIDs: visible)
        && !canOpenWindow(hasAXWindows: false, visibleIDs: nil))
check("partial AX lookup without a visible window does not skip status reveal",
      canOpenWindow(hasAXWindows: nil, visibleIDs: visible))

@MainActor func appeared(_ stepThatShowsWindow: Policy.Step, late: Bool = false) async -> Policy.Step? {
    var chosenAt: Policy.Step?
    let prior = Policy.visibleIDs(in: late ? [] : [offScreen], ownPID: 99)
    let resolved: (Int?, Failure?) = await Policy.resolve(first: .reopen, budget: nil, previouslyVisible: prior,
                                                        now: { 0 }, allowed: { true }, unavailable: { unavailable }) { _ in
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
let afterQuit: (Int?, Failure?) = await Policy.resolve(first: .reopen, budget: nil, now: { 0 },
                                                     allowed: { stillRunning },
                                                     unavailable: { stillRunning ? unavailable : Failure("gone", .gone) }) { _ in
    stillRunning = false
    return true
} wait: { _, end, _ -> Look in
    await Policy.poll(until: end, probeTimeout: 3, now: { 0 }, current: { stillRunning }, pause: { _ in }) { _ in
        exitLookups += 1
        return Look(failure: unavailable)
    }
}
check("zero polls after the app quits yield gone", exitLookups == 0 && afterQuit.1?.note == "gone")

let firstBudget = Policy.Budget(pickExpires: 120, switchingWindow: false)
let switchBudget = Policy.Budget(pickExpires: 120, switchingWindow: true)
check("cutoffs leave the original ticket's grant and handoff budgets",
      firstBudget.deadline == 108.5 && switchBudget.deadline == 107.5)
var clock = firstBudget.deadline - 0.5
var actions: [Policy.Step] = []
var timeouts: [TimeInterval] = []
let clipped: (Int?, Failure?) = await Policy.resolve(first: .reopen, budget: firstBudget, now: { clock },
                                                   allowed: { true }, unavailable: { unavailable }) { step in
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
let early: (Int?, Failure?) = await Policy.resolve(first: .reopen, budget: switchBudget, now: { clock },
                                                 allowed: { true }, unavailable: { unavailable }) { step in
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

@MainActor func slowReveal(reopenShowsAt: TimeInterval?, statusShowsAfter: TimeInterval?,
                           statusCanDispatch: Bool = true) async -> Bool {
    let budget = Policy.Budget(pickExpires: 20, switchingWindow: false)
    var clock: TimeInterval = 1
    var statusAt: TimeInterval?
    let outcome: (Int?, Failure?) = await Policy.resolve(first: .reopen, budget: budget,
        now: { clock }, allowed: { true }, unavailable: { unavailable }) { step in
        if step == .statusMenu {
            guard statusCanDispatch else { return false }
            clock += Policy.Budget.menuReadLimit
            statusAt = clock
        }
        return true
    } wait: { _, end, _ -> Look in
        await Policy.poll(until: end, probeTimeout: 3, now: { clock }, current: { true },
                          pause: { clock += $0 }) { _ in
            clock += 0.04
            let statusVisibleAt = statusAt.flatMap { called in statusShowsAfter.map { called + $0 } }
            let isVisible = clock >= min(reopenShowsAt ?? .infinity, statusVisibleAt ?? .infinity)
            return Look(choice: isVisible ? 1 : nil)
        }
    }
    return outcome.0 == 1 && outcome.1 == nil && clock < budget.deadline
}

check("first pick sees a window 4 seconds after reopen even when no menu command is available",
      await slowReveal(reopenShowsAt: 5, statusShowsAfter: nil, statusCanDispatch: false))
check("first pick sees a window 3 seconds after the status command",
      await slowReveal(reopenShowsAt: nil, statusShowsAfter: 3))

var activationClock = 0.0
let activationOnly: Look = await Policy.poll(until: Policy.Budget.activationWait, probeTimeout: 3,
    now: { activationClock }, current: { true }, pause: { activationClock += $0 }) { _ in
    Look(hasWindow: true)
}
check("window evidence alone cannot end the old activation wait in 516 ms",
      activationOnly.hasWindow && activationClock >= 0.7)

let statusChrome = Policy.isDocumentWindow(role: "AXMenuBarItem", subrole: nil)
let statusPanel = Policy.isDocumentWindow(role: "AXWindow", subrole: "AXSystemDialog")
check("AX chrome does not prevent the fallback, even when AXWindows is nonempty",
      !statusChrome && !statusPanel && canOpenWindow(hasAXWindows: statusChrome || statusPanel, visibleIDs: visible))
check("verified AX standard window protects a minimized or other-Space document",
      Policy.isDocumentWindow(role: "AXWindow", subrole: "AXStandardWindow"))

let source = WindowPickerBroker.Source(windowID: 0, pid: 42, launched: .launchServices(Date(timeIntervalSince1970: 50)),
                                        app: "Agent", title: "", bundleID: "test.agent", kind: .app(hidden: false))
check("same launch still matches after switching away from regular activation policy",
      source.matchesOwner(bundle: "test.agent", launchMatches: true))
check("a different launch or bundle is never eligible",
      !source.matchesOwner(bundle: "test.agent", launchMatches: false)
        && !source.matchesOwner(bundle: "other.agent", launchMatches: true))
check("selection and window switch log a host-only stage on one line",
      Policy.failureLine("selection", failure: Failure("Window unavailable.", .staleWindow)) ==
        "Choose App: selection failed: Window unavailable. [stage: stale-window]"
        && Policy.failureLine("window switch", failure: Failure("Window unavailable.\nTry again.", .grantBounds)) ==
            "Choose App: window switch failed: Window unavailable. Try again. [stage: grant-bounds]")

let revealedWindows: [(id: UInt32, title: String)] = [(2, "Other"), (3, "Main")]
check("an app pick after reveal prefers the unique main title or the first window",
      Policy.chooseWindow(in: revealedWindows, original: nil, afterReveal: true, preferredMainTitle: "Main") == 3
        && Policy.chooseWindow(in: revealedWindows, original: nil, afterReveal: true, preferredMainTitle: nil) == 2
        && Policy.chooseWindow(in: [(2, "Other"), (3, "Main"), (4, "Main")],
                               original: nil, afterReveal: true, preferredMainTitle: "Main") == 2)
check("an app pick after reveal accepts its single eligible window",
      Policy.chooseWindow(in: [(2, "Other")], original: nil, afterReveal: true, preferredMainTitle: "Main") == 2)

let original = (id: UInt32(1), title: "Settings")
check("exact picks accept only a same-title replacement after reveal",
      Policy.chooseWindow(in: [(2, "Settings")], original: original, afterReveal: true, preferredMainTitle: nil) == 2
        && Policy.chooseWindow(in: [(2, "Other")], original: original, afterReveal: true, preferredMainTitle: "Other") == nil
        && Policy.chooseWindow(in: [(1, "Settings")], original: original, afterReveal: false, preferredMainTitle: nil) == 1)
check("exact recovery rejects existing siblings, ambiguity and a retitled original",
      Policy.chooseWindow(in: [(2, "Settings")], original: original, afterReveal: false, preferredMainTitle: nil) == nil
        && Policy.chooseWindow(in: [(2, "Settings"), (3, "Other")], original: original,
                               afterReveal: true, preferredMainTitle: "Settings") == nil
        && Policy.chooseWindow(in: [(1, "Other")], original: original, afterReveal: true, preferredMainTitle: nil) == nil)

check("partial AX with retained inventory permits agent reveal and protects ordinary documents",
      Policy.canOpenWindow(hasAXWindows: nil, agentApp: true, knownWindow: true, visibleIDs: [])
        && !Policy.canOpenWindow(hasAXWindows: nil, agentApp: false, knownWindow: true, visibleIDs: [])
        && !Policy.canOpenWindow(hasAXWindows: nil, agentApp: false, knownWindow: nil, visibleIDs: [])
        && Policy.canOpenWindow(hasAXWindows: nil, agentApp: false, knownWindow: false, visibleIDs: [])
        && !Policy.canOpenWindow(hasAXWindows: true, agentApp: true, knownWindow: false, visibleIDs: []))

func exact(id: UInt32 = 1, pid: Int32 = 42, launch: TimeInterval = 50, title: String = "Settings",
           bundle: String = "test.agent") -> WindowPickerBroker.Source {
    .init(windowID: id, pid: pid, launched: .launchServices(Date(timeIntervalSince1970: launch)),
          app: "Agent", title: title, bundleID: bundle)
}
func canRetry(_ candidate: WindowPickerBroker.Source, stage: Policy.Stage = .grantBounds,
              alreadyRetried: Bool = false, now: TimeInterval = 19) -> Bool {
    Policy.canRetryGrantBounds(stage: stage, alreadyRetried: alreadyRetried, original: exact(), candidate: candidate,
                               now: now, expires: 20)
}
check("bounds retry can run once before expiry for the same exact window",
      canRetry(exact()) && !canRetry(exact(), alreadyRetried: true) && !canRetry(exact(), now: 20)
        && !canRetry(exact(), stage: .grantVanished))
check("bounds retry refuses another id, pid, launch, title or bundle",
      [exact(id: 2), exact(pid: 43), exact(launch: 51), exact(title: "Other"), exact(bundle: "other.agent")]
        .allSatisfy { !canRetry($0) })

var lookups = 0
var transientClock = 0.0
let afterPartial: Look = await Policy.poll(until: 1, probeTimeout: 3, now: { transientClock },
    current: { true }, pause: { transientClock += $0 }) { _ in
    lookups += 1
    if lookups == 1 { return Look(failure: Failure("Catalog incomplete.", .emptyCatalog), retryLookup: true) }
    return Look(choice: 1)
}
check("a transient catalog note allows polling to find the window", lookups == 2 && afterPartial.choice == 1)
let shortBudget = Policy.Budget(pickExpires: 20, switchingWindow: false)
var shortBudgetProbed = true
for remaining in [1.30, 1.35, 1.44] {
    let now = shortBudget.deadline - remaining
    let end = shortBudget.waitUntil(.reopen, now: now)
    let result: Look = await Policy.poll(until: end, probeTimeout: 3, now: { now + 0.01 }, current: { true },
                                        pause: { _ in }) { _ in Look(choice: 1) }
    shortBudgetProbed = shortBudgetProbed && result.choice == 1
}
check("reopen gets a catalog inspection with 1.30 to 1.44 seconds remaining", shortBudgetProbed)

for hasWindow in [false, true] {
    var waits: [Policy.Step] = []
    var steps: [Policy.Step] = []
    let outcome: (Int?, Failure?) = await Policy.resolve(first: .reopen, budget: shortBudget,
        now: { 1 }, allowed: { true }, unavailable: { unavailable }) { step in
        steps.append(step)
        return true
    } wait: { step, _, _ -> Look in
        waits.append(step)
        if waits.count == 1 {
            return Look(hasWindow: hasWindow, failure: Failure("Catalog incomplete.", .emptyCatalog), retryLookup: true)
        }
        return Look(choice: 1)
    }
    check(hasWindow ? "a budgeted document window skips the menu and keeps observing reopen"
                    : "a retryable reopen lookup still permits the status command",
          outcome.0 == 1 && outcome.1 == nil && waits == [.reopen, hasWindow ? .reopen : .statusMenu]
            && steps == (hasWindow ? [.reopen] : [.reopen, .statusMenu]))
}

for followUp in [nil, Policy.Step.reopen, .statusMenu] {
    let catalogFailure = Failure("Catalog incomplete.", .emptyCatalog)
    var clock = shortBudget.deadline - 2
    var steps: [Policy.Step] = []
    var waits: [Policy.Step] = []
    let outcome: (Int?, Failure?) = await Policy.resolve(first: .reopen, budget: shortBudget,
        now: { clock }, allowed: { true }, unavailable: { unavailable }) { step in
        steps.append(step)
        return true
    } wait: { step, _, _ -> Look in
        waits.append(step)
        if waits.count == 1 {
            clock = shortBudget.deadline - (followUp == nil ? 0.1 : 1.5)
            return Look(hasWindow: followUp == .reopen, failure: catalogFailure, retryLookup: true)
        }
        return Look()
    }
    let expectedWaits: [Policy.Step] = [.reopen] + (followUp.map { [$0] } ?? [])
    let expectedSteps: [Policy.Step] = followUp == .statusMenu ? [.reopen, .statusMenu] : [.reopen]
    let label = followUp.map { "empty \($0) wait keeps the earlier catalog failure" }
        ?? "skipping a reopen wait with too little time keeps the earlier catalog failure"
    check(label, outcome.0 == nil && outcome.1?.note == catalogFailure.note
        && outcome.1?.stage == .emptyCatalog && waits == expectedWaits && steps == expectedSteps)
}

print("\(passed) of \(passed + failed) cases passed")
exit(failed == 0 ? 0 : 1)
