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
