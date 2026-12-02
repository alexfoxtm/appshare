import Foundation

typealias App = StageCaptureWindows.Application
typealias Window = StageCaptureWindows.Window

let first = App(pid: 101, bundleID: "test.appshare.fixture")
let second = App(pid: 202, bundleID: first.bundleID)
let selected = Window(id: 20, owner: second, onStage: true)
let firstInstance = Window(id: 10, owner: first, onStage: true)
let popover = Window(id: 21, owner: second, onStage: true)
let offStage = Window(id: 22, owner: second, onStage: false)

let windows = [firstInstance, selected, popover, offStage]
let plan = StageCaptureWindows(selectedID: selected.id, owner: second, applications: [first, second], windows: windows)
let closed = StageCaptureWindows(selectedID: selected.id, owner: second, applications: [first, second],
                                 windows: [offStage, selected, firstInstance])
precondition(plan == .windows([20, 21]) && closed == .windows([20]),
             "The second instance keeps only its selected window and current on-stage popover.")
print("Duplicate fixture: second window and popover only, then just the second window.")

let firstIDMissing = StageCaptureWindows(selectedID: selected.id, owner: second, applications: [second],
                                         windows: [firstInstance, offStage])
precondition(firstIDMissing == .windows([20]),
             "A duplicate omitted from the app list must not admit its window or drop the selected ID.")
print("Incomplete app list: the first instance's raw window still forces an exact allowlist.")

let stage = try String(contentsOfFile: "Sources/SillHost/VirtualStage.swift", encoding: .utf8)
let coordinator = try String(contentsOfFile: "Sources/SillHost/StreamCoordinator.swift", encoding: .utf8)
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
