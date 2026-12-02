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
             && stage.contains("retention = captureWindows(for: p, application: app, in: look.content,")
             && stage.contains("retained?.allows(id: id, pid: pid, ownerPID: p.pid,")
             && stage.contains("windows: windows, returningHome: lastReleased?.windowID")
             && sizer.contains("CFEqual(parent, placement.element)")
             && sizer.contains("let raw, CFEqual(raw, parent)")
             && coordinator.contains("stage.allowsOrdinaryWindow(id: cover.id, pid: cover.pid) else {\n                injector.rejectPointerDown(event, from: device)"),
             "Ordinary stage retention, capture, and input coverage use the exact attachment policy.")
let stageCatch = coordinator[prepare.upperBound..<fallback.lowerBound]
let release = stageCatch.range(of: "await stage.releaseHome()")!
precondition(filter.contains("guard owner.matches(selected) else { throw Failure.captureTargetLost }")
             && stageCatch[..<release.lowerBound].contains("if case .superseded? = failure { return }")
             && stageCatch[..<release.lowerBound].contains("guard !shuttingDown else")
             && stageCatch[release.upperBound...].contains("guard !shuttingDown else")
             && stageCatch[release.upperBound...].contains("guard stage.acquisitionToken == token else { return }")
             && stageCatch[release.upperBound...].contains("guard stageOwner?.ownsLiveWindow(w) == true"),
             "Real-window fallback must reject supersession and prove the selected window still belongs to the original launch.")
print("Stage fallback: shutdown and supersession fence recovery, and the live owner must match.")

// An exact capture may admit its verified dialog and evict an unrelated same-owner document only
// after the current catalog has classified them with the selected window still on stage.
let catalogued: Set<UInt32> = [selected.id, dialog.id, document.id]
precondition(StageCaptureWindows.mayEvictSameOwner(id: document.id, selectedOnStage: true, catalogued: catalogued)
             && plan.allows(id: dialog.id, pid: second.pid, ownerPID: second.pid, returningHome: nil)
             && filter.contains("SCContentFilter(display: scDisplay, including: windows), true")
             && filter.contains("SCContentFilter(display: scDisplay, including: [app], exceptingWindows: []), false")
             && coordinator.contains("exactStageToken = prepared.exactWindowList ? stageCaptureToken : nil")
             && coordinator.contains("exactWindowList: exactStageToken != nil")
             && capture.contains("if exactWindowList {")
             && capture.contains("guard #available(macOS 14.2, *) else { throw VirtualStage.Failure.captureContentUnavailable }\n            config.includeChildWindows = false"),
             "The exact list excludes implicit children and the catalogued dialog stays eligible for input.")
print("Exact-list fixture: known attachment retained, classified document evictable, exact stream option wired.")

let nextTab = Window(id: 25, owner: second, onStage: true)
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
precondition(!StageCaptureWindows.mayEvictSameOwner(id: nextTab.id, selectedOnStage: false, catalogued: [nextTab.id])
             && !StageCaptureWindows.mayEvictSameOwner(id: dialog.id, selectedOnStage: true, catalogued: [selected.id, document.id])
             && !closed.allows(id: dialog.id, pid: second.pid, ownerPID: second.pid, returningHome: nil)
             && otherButton && !refusedUp && realUp && ownRejectedRepeat && subsequentDownUp
             && stage.contains("if sameOwner, !StageCaptureWindows.mayEvictSameOwner(")
             && stage.contains("if case .windows = current.filter, !selected.isOnScreen { return nil }")
             && coordinator.contains("if let input, Self.interactionProbePosition(input) != nil, exactStageInput, !exactStageInputReady")
             && coordinator.contains("installed.token == stage.acquisitionToken, capture.currentStream != nil")
             && coordinator.contains("stage.placement?.windowID == id\n            && catalog.tabSwaps[id] == nil")
             && coordinator.contains("let cover = Self.topmostWindow(at: point, requiring: (selected.windowID, selected.pid, rect))")
             && coordinator.components(separatedBy: "case .rejectedDown(let event, let device):\n                injector.rejectPointerDown(event, from: device)").count == 3
             && injector.contains("action == .leftUp, !left.rejectedDowns.allowsUp(from: device, owner: left.owner)")
             && injector.contains("action == .rightUp, !right.rejectedDowns.allowsUp(from: device, owner: right.owner)"),
             "During a handoff, new input waits for its capture, unclassified windows stay put, and a rejected up leaves another device's drag held.")
print("Handoff fixture: tab and dialog kept, stale stage input blocked, and each drag keeps its own release.")
