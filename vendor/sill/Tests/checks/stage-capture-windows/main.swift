import Foundation

typealias App = StageCaptureWindows.Application
typealias Window = StageCaptureWindows.Window

let first = App(pid: 101, bundleID: "test.appshare.fixture")
let second = App(pid: 202, bundleID: first.bundleID)
let selected = Window(id: 20, owner: second, onStage: true)
let firstInstance = Window(id: 10, owner: first, onStage: true)
let dialog = Window(id: 21, owner: second, onStage: true)
let offStage = Window(id: 22, owner: second, onStage: false)

let windows = [firstInstance, selected, dialog, offStage]
let plan = StageCaptureWindows(selectedID: selected.id, owner: second, applications: [first, second],
                               windows: windows, returningHome: nil) { _ in [dialog.id, offStage.id] }
let closed = StageCaptureWindows(selectedID: selected.id, owner: second, applications: [first, second],
                                 windows: [offStage, selected, firstInstance], returningHome: nil) { _ in [] }
precondition(plan == .windows([selected.id, dialog.id]) && closed == .windows([selected.id])
             && plan.allows(id: dialog.id, pid: dialog.owner.pid, ownerPID: second.pid, returningHome: nil),
             "An on-stage dialog with confirmed attachment survives refresh and is treated as part of the selected window.")
print("Duplicate fixture: selected window and verified dialog only, then selected window alone.")

// The raw capture snapshot still sees both layer-zero windows after a delayed or refused return.
// Even stale attachment evidence for the outgoing window cannot let it back into the filter.
let document = Window(id: 23, owner: second, onStage: true)
let returningHome = Window(id: 24, owner: second, onStage: true)
let obstructing = [document, returningHome, firstInstance]
let failedReturn = StageCaptureWindows(selectedID: selected.id, owner: second, applications: [first, second],
                                       windows: windows + [document, returningHome], returningHome: returningHome.id) { candidates in
    precondition(candidates == [dialog.id, document.id], "Only on-stage same-owner candidates can be checked for attachment.")
    return [dialog.id, returningHome.id, firstInstance.id]
}
precondition(failedReturn == .windows([selected.id, dialog.id]) && obstructing.allSatisfy {
    !failedReturn.allows(id: $0.id, pid: $0.owner.pid, ownerPID: second.pid, returningHome: returningHome.id)
}, "An independent document and the returning window cannot be retained, captured, or treated as allowed covers.")
print("Delayed return fixture: raw snapshot retains the same-PID document and outgoing window, and policy excludes both.")

let firstIDMissing = StageCaptureWindows(selectedID: selected.id, owner: second, applications: [second],
                                         windows: [firstInstance, offStage], returningHome: nil) { _ in [] }
precondition(firstIDMissing == .windows([20]),
             "A duplicate omitted from the app list must not admit its window or drop the selected ID.")
print("Incomplete app list: the first instance's raw window still forces an exact allowlist.")

let single = StageCaptureWindows(selectedID: selected.id, owner: second, applications: [second],
                                  windows: [selected, document], returningHome: nil) { _ in
    preconditionFailure("Single-instance capture should not need attachment proof.")
}
precondition(single == .application, "Single-instance capture keeps the application filter.")

let stage = try String(contentsOfFile: "Sources/SillHost/VirtualStage.swift", encoding: .utf8)
let coordinator = try String(contentsOfFile: "Sources/SillHost/StreamCoordinator.swift", encoding: .utf8)
let capture = try String(contentsOfFile: "Sources/SillHost/WindowCapture.swift", encoding: .utf8)
let injector = try String(contentsOfFile: "Sources/SillHost/InputInjector.swift", encoding: .utf8)
let sizer = try String(contentsOfFile: "Sources/SillHost/WindowSizer.swift", encoding: .utf8)
let filterStart = stage.range(of: "private func ordinaryFilter")!.lowerBound
let filterEnd = stage.range(of: "func prepare(window:", range: filterStart..<stage.endIndex)!.lowerBound
let filter = stage[filterStart..<filterEnd]
precondition(filter.contains("for attempt in 0..<3") && filter.contains("timeout: remaining")
             && filter.contains("if attempt == 0 { deadline = ContinuousClock.now + .milliseconds(1500) }")
             && filter.contains("if attempt == 2, livePID == nil { throw Failure.captureTargetLost }"),
             "One complete lookup omitting the selected window must leave room for a bounded retry.")
print("Stage lookup: the first omission can retry within the lookup budget.")

let selectStart = coordinator.range(of: "func select(_ source:")!.lowerBound
let prepare = coordinator.range(of: "try await stage.prepare(", range: selectStart..<coordinator.endIndex)!
let fallback = coordinator.range(of: "if sourceRect == nil", range: prepare.upperBound..<coordinator.endIndex)!
precondition(coordinator.contains("await self.select(source, refreshingStageCapture: source == .window(id))")
             && coordinator[prepare.upperBound..<fallback.lowerBound].contains("refreshingStageCapture: refreshingStageCapture")
             && stage.contains("if let ordinaryOwner, ordinaryOwner.pid != p.pid || !ordinaryOwner.isRunning")
             && stage.contains("independent = relationships.independent")
             && stage.contains("retained?.allows(id: id, pid: pid, ownerPID: p.pid,")
             && stage.contains("windows: windows, returningHome: lastReleased?.windowID")
             && sizer.contains("CFEqual(parent, placement.element)")
             && sizer.contains("if CFEqual(raw, parent)")
             && coordinator.contains("stage.allowsOrdinaryWindow(id: cover.id, pid: cover.pid) else {\n                injector.rejectPointerDown(event, from: device)"),
             "Ordinary stage retention, capture, and input coverage use the exact attachment policy.")
let stageCatch = coordinator[prepare.upperBound..<fallback.lowerBound]
let release = stageCatch.range(of: "await stage.releaseOwnedHome(display: nil, generation: nil, token: token)")!
precondition(filter.contains("guard owner.matches(selected) else { throw Failure.captureTargetLost }")
             && stageCatch[..<release.lowerBound].contains("if case .superseded? = failure { return }")
             && stageCatch[..<release.lowerBound].contains("guard !shuttingDown else")
             && stageCatch[release.upperBound...].contains("guard !shuttingDown else")
             && stageCatch[release.upperBound...].contains("guard stage.acquisitionToken == token else { return }")
             && stageCatch[release.upperBound...].contains("guard stageOwner?.ownsLiveWindow(w) == true"),
             "Real-window fallback must reject supersession and prove the selected window still belongs to the original launch.")
print("Stage fallback: shutdown and supersession fence recovery, and the live owner must match.")

precondition(plan.allows(id: dialog.id, pid: second.pid, ownerPID: second.pid, returningHome: nil)
             && filter.contains("SCContentFilter(display: scDisplay, including: windows), true")
             && filter.contains("SCContentFilter(display: scDisplay, including: [app], exceptingWindows: []), false")
             && coordinator.contains("exactStageToken = prepared.exactWindowList ? stageCaptureToken : nil")
             && coordinator.contains("exactWindowList: exactStageToken != nil")
             && capture.contains("if exactWindowList {")
             && capture.contains("guard #available(macOS 14.2, *) else { throw VirtualStage.Failure.captureContentUnavailable }\n            config.includeChildWindows = false"),
             "The exact list excludes implicit children and the catalogued dialog stays eligible for input.")
print("Exact-list fixture: known attachment retained and the exact stream option is wired.")

let dragConnection = NSObject(), refusedConnection = NSObject()
let dragOwner = ObjectIdentifier(dragConnection), refused = ObjectIdentifier(refusedConnection)
var left = RejectedStageButtonDowns(), right = RejectedStageButtonDowns()
left.rejected(refused)
left.rejected(refused)
right.rejected(dragOwner)
let otherButton = right.allowsUp(from: refused, owner: nil)
let refusedUp = left.allowsUp(from: refused, owner: dragOwner)
let realUp = left.allowsUp(from: dragOwner, owner: dragOwner)
let ownRejectedRepeat = right.allowsUp(from: dragOwner, owner: dragOwner)
left.rejected(refused)
left.clear(refused)
let subsequentDownUp = left.allowsUp(from: refused, owner: nil)
precondition(!closed.allows(id: dialog.id, pid: second.pid, ownerPID: second.pid, returningHome: nil)
             && otherButton && !refusedUp && realUp && ownRejectedRepeat && subsequentDownUp
             && stage.contains("if sameOwner, !StageCaptureWindows.mayEvictSameOwner(")
             && stage.contains("if case .windows = current.filter, !selected.isOnScreen { return nil }")
             && coordinator.contains("stageInputFenced, !exactStageInputReady {")
             && coordinator.contains("installed.token == stage.acquisitionToken, capture.currentStream === installed.stream")
             && coordinator.contains("stage.placement?.windowID == id\n            && catalog.tabSwaps[id] == nil")
             && coordinator.contains("let cover = Self.frontWindow(at: point, requiring: (selected.windowID, selected.pid, rect))")
             && coordinator.components(separatedBy: "case .refusedStagePointer(let event, let device):\n                refuseStagePointer(event, from: device)").count == 3
             && injector.contains("left.rejectedDowns.allowsUp(from: device, owner: left.owner, stageSuccessorOf: stageSuccessorOf)")
             && injector.contains("right.rejectedDowns.allowsUp(from: device, owner: right.owner, stageSuccessorOf: stageSuccessorOf)"),
             "During a handoff, new input waits for its capture, unclassified windows stay put, and a rejected up leaves another device's drag held.")
print("Handoff fixture: tab and dialog kept, stale stage input blocked, and each drag keeps its own release.")

// Main path: the switch closes before lookup, then a proved capture, tab, and returning drag work.
do {
    let successor = NSObject()
    let nextRoute = ObjectIdentifier(successor)
    var earlyPress = RejectedStageButtonDowns()
    earlyPress.rejected(dragOwner)
    earlyPress.rejected(nextRoute)
    var latePress = earlyPress
    let earlyUp = earlyPress.allowsUp(from: nextRoute, owner: dragOwner) { $0 == dragOwner }
    latePress.transfer(from: dragOwner, to: nextRoute)
    let lateUp = latePress.allowsUp(from: nextRoute, owner: nextRoute) { _ in
        preconditionFailure("After departure, the successor owns the drag directly.")
    }
    precondition(StageCaptureWindows.fencesInput(switchingToWindow: true, stageEnabled: true, exact: false)
                 && !StageCaptureWindows.fencesInput(switchingToWindow: true, stageEnabled: false, exact: false)
                 && !StageCaptureWindows.fencesInput(switchingToWindow: false, stageEnabled: true, exact: false)
                 && StageCaptureWindows.mayPublish(sameAcquisition: true, samePlacement: true, liveDisplay: true,
                                                   liveSelectedOwner: true, boundCrop: true, installedStream: true)
                 && StageCaptureWindows.mayAdoptTab(exact: true, sharedTabGroup: true)
                 && StageCaptureWindows.mayAdoptTab(exact: false, sharedTabGroup: false)
                 && StageCaptureWindows.mayEvictSameOwner(id: document.id, selectedOnStage: true, independent: [document.id])
                 && earlyUp && lateUp
                 && StageCaptureWindows.allowsDrag(from: nextRoute, owner: nextRoute, sameCapture: true),
                 "A verified exact stage can go live, follow a proven tab, and let the successor finish its own drag.")
    let landingStart = coordinator.range(of: "private func stagePointerProbePosition")!.lowerBound
    let landingEnd = coordinator.range(of: "private func raiseIfInteracting", range: landingStart..<coordinator.endIndex)!.lowerBound
    let landing = coordinator[landingStart..<landingEnd]
    precondition(landing.contains("if case .pointer(.move, let x, let y) = event, injector.isDragging")
                 && landing.contains("applyStagePointerUp(event, in: onStage ? rect : .null, from: device)")
                 && landing.contains("guard exactStageInputReady, !rect.isNull, rect == stage.captureRectOnScreen")
                 && landing.contains("!injector.ownsStageDrag(from: device, epoch: installed.epoch)")
                 && landing.contains("guard let cover = Self.frontWindow(at: point, requiring: (selected.windowID, selected.pid, rect))")
                 && injector.contains("var isDragging: Bool { left.isDown || right.isDown }")
                 && injector.contains("let button = left.isDown ? left : right")
                 && injector.contains("state.stageEpoch = stageEpoch"),
                 "A hover skips the drag probe, a release can go at the pointer, and an installed drag uses the live crop and hit.")
    print("Mixed stage main path: safe hover, installed owner drag, and authenticated release before or after departure.")
}

// Failure path: an ambiguous new surface may neither take ownership nor receive pointer input.
do {
    let successor = NSObject()
    let nextRoute = ObjectIdentifier(successor)
    let unrelated = NSObject()
    let otherRoute = ObjectIdentifier(unrelated)
    let elevatedPanel = Window(id: 26, owner: second, onStage: true)
    var refusedPress = RejectedStageButtonDowns()
    refusedPress.rejected(refused)
    refusedPress.rejected(refused)
    let earlyForeignUp = refusedPress.allowsUp(from: nextRoute, owner: dragOwner) { $0 == refused }
    refusedPress.transfer(from: refused, to: nextRoute)
    let lateForeignUp = refusedPress.allowsUp(from: nextRoute, owner: dragOwner) { $0 == refused }
    let unrelatedUp = refusedPress.allowsUp(from: otherRoute, owner: dragOwner) { _ in false }
    let unmatchedUp = refusedPress.allowsUp(from: nextRoute, owner: nil) { _ in
        preconditionFailure("A successor cannot release a button with no held owner.")
    }
    precondition(!earlyForeignUp && !lateForeignUp && !unrelatedUp && !unmatchedUp
                 && refusedPress.allowsUp(from: dragOwner, owner: dragOwner) { _ in false }
                 && !StageCaptureWindows.allowsDrag(from: otherRoute, owner: dragOwner, sameCapture: true)
                 && !StageCaptureWindows.allowsDrag(from: dragOwner, owner: dragOwner, sameCapture: false)
                 && !StageCaptureWindows.mayPublish(sameAcquisition: true, samePlacement: true, liveDisplay: false,
                                                    liveSelectedOwner: true, boundCrop: true, installedStream: true)
                 && !StageCaptureWindows.mayAdoptTab(exact: true, sharedTabGroup: false)
                 && !StageCaptureWindows.mayEvictSameOwner(id: dialog.id, selectedOnStage: true, independent: [document.id])
                 && !StageCaptureWindows.mayEvictSameOwner(id: document.id, selectedOnStage: false, independent: [document.id])
                 && !plan.allows(id: elevatedPanel.id, pid: second.pid, ownerPID: second.pid, returningHome: nil),
                 "Lost display, unknown attachment, unverified tab, and elevated cover each fail closed. The rejected up cannot end another drag.")
    let commit = coordinator.range(of: "stage.mayPublishExactOrdinaryCapture")!
    precondition(coordinator[commit.upperBound...].contains("await capture.stop(owned: exactStageStream)")
                 && coordinator[commit.upperBound...].contains("$0 = (committed: true, pending: nil)")
                 && coordinator.contains("guard !normalLayerOnly || (info[kCGWindowLayer as String] as? Int) == 0")
                 && coordinator.contains("guard staged, stage.adoptTab(nextW, exact: true) else")
                 && injector.contains("left.rejectedDowns.transfer(from: device, to: successor)")
                 && injector.contains("right.rejectedDowns.transfer(from: device, to: successor)")
                 && coordinator.contains("routes[owner]?.encrypted == true, routes[owner]?.fingerprint == key")
                 && coordinator.contains("handoff.key == key, handoff.lock == lockGate.snapshot")
                 && coordinator.contains("return buttonHandoffSuccessor(excluding: owner, key: key) === successor")
                 && sizer.contains("(modal as? Bool) == false"),
                 "The live paths check the acquisition, frontmost hit, AX proof, and verified route transfer.")
    let retryStart = coordinator.range(of: "if let token = stageCaptureToken, let owner = stageOwner, let w = picked")!.lowerBound
    let retryEnd = coordinator.range(of: "} else if picture == .placeholder", range: retryStart..<coordinator.endIndex)!.lowerBound
    let retry = coordinator[retryStart..<retryEnd]
    let realStart = fallback.lowerBound
    let realEnd = coordinator.range(of: "case .desktop:", range: realStart..<coordinator.endIndex)!.lowerBound
    let real = coordinator[realStart..<realEnd]
    let raiseStart = coordinator.range(of: "private func activateAndRaise")!.lowerBound
    let raiseEnd = coordinator.range(of: "private func fallbackOwner", range: raiseStart..<coordinator.endIndex)!.lowerBound
    let raise = coordinator[raiseStart..<raiseEnd]
    precondition(real.contains("SCContentFilter(desktopIndependentWindow: w)")
                 && retry.contains("SCContentFilter(desktopIndependentWindow: w)")
                 && real.contains("activateAndRaise(window: w, exactOwner: exactFallbackOwner)")
                 && retry.contains("activateAndRaise(window: w, exactOwner: exactFallbackOwner)")
                 && real.contains("fitToViewport(w, exactOwner: exactFallbackOwner)")
                 && retry.contains("guard owner.ownsLiveWindow(w)")
                 && retry.contains("exactFallbackOwner: exactFallbackOwner")
                 && raise.range(of: "guard let element = exactStageFallbackElement(for: w, owner: exactOwner) else { return }")!.lowerBound
                    < raise.range(of: "guard activate(pid: pid)")!.lowerBound
                 && coordinator.contains("guard let element = exactStageFallbackElement(for: window, owner: exactOwner) else { return nil }\n            result = sizer.fit(element, of: window, to: target, exactIdentity: true)")
                 && coordinator.contains("fitToViewport(w, exactOwner: fallbackOwner(for: id))")
                 && coordinator.contains("exactStageFallbackElement(for: window, owner: owner) else { return }")
                 && coordinator.contains("WindowSizer.scopedElement(windowID: window.windowID, pid: owner.pid, title: window.title, bounds: live)")
                 && sizer.contains("guard (name == title) == isSelected else { return nil }"),
                 "Both exact fallbacks keep the picked capture, and a missing exact match stops AX mutation on select and follow-up.")
    print("Mixed stage failure path: foreign drag and releases refused, and ambiguous AX leaves both exact fallbacks in place.")
}
