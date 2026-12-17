import Foundation

// One main case and one failure case for the live share's warning in the native menu
// (StatusItemController.swift) and its ownership (LiveShareNote.swift): the current share's own
// note beside Stop, and the owners that must never inherit it.

var failures = 0
func check(_ passes: Bool, _ name: String) {
    if passes { print("ok \(name)") } else { failures += 1; print("FAIL \(name)") }
}

let menuSource = (try? String(contentsOfFile: "Sources/SillMenuBar/StatusItemController.swift",
                              encoding: .utf8)) ?? ""
let coordinatorSource = (try? String(contentsOfFile: "Sources/SillHost/StreamCoordinator.swift",
                                      encoding: .utf8)) ?? ""

// main: a live share shows its own input note whole, a picker shows the note it owns, and the menu
// appends that row after Stop Sharing, read-only, with the full detail.
func mainCase() {
    let window = LiveShareNoteOwner.window(UUID())
    let busy = "The Mac’s input wasn’t changed because another app is using the microphone. Choose AppShare Microphone in the shared app, or end the call and share again."
    let note = LiveShareNote(text: busy, owner: window)
    check(ShareNotice.active(note, owner: window, sharing: true, mirror: false) == busy,
          "main: a live share shows its input note")
    let long = String(repeating: "The Mac’s input couldn’t be changed. Choose AppShare Microphone in the shared app’s settings. ", count: 12)
    check(ShareNotice.active(LiveShareNote(text: long, owner: window), owner: window,
                             sharing: true, mirror: false) == long,
          "main: a long note is carried whole, not shortened")
    let picker = ObjectIdentifier(NSObject())
    check(LiveShareNote.matching(LiveShareNote(text: "Choose the app again to retry.", owner: .picker(picker)),
                                 owner: .picker(picker)) == "Choose the app again to retry.",
          "main: a picker shows the note it owns")

    guard let stop = menuSource.range(of: "primary = compactShareActions"),
          let warning = menuSource.range(of: "primary.append(MenuEntry(kind: .item, title: \"Sharing Warning\""),
          let entry = menuSource.range(of: "enabled: false, attention: true, help: notice") else {
        check(false, "main: the AppShare menu appends the warning after Stop Sharing, read-only")
        return
    }
    check(stop.lowerBound < warning.lowerBound,
          "main: the warning comes after Stop Sharing, which stays first")
    check(menuSource[warning.lowerBound..<entry.upperBound].contains("subtitle: notice"),
          "main: the warning row carries the whole note as its subtitle and help")
    check(menuSource.contains("ShareNotice.active(coordinator.scopedWindowNoteRecord")
            && menuSource.contains("owner: coordinator.liveShareNoteOwner"),
          "main: the warning reads the live share's note for its exact owner")
}

// failure: an unrelated Virtual Desktop or Mirror never inherits an earlier share's note,
// retirement drops it, and a resolved or empty note leaves no warning.
func failureCase() {
    let window = LiveShareNoteOwner.window(UUID())
    let desktop = LiveShareNoteOwner.virtualDesktop(UUID())
    let note = LiveShareNote(text: "The Mac’s input wasn’t changed because another app is using the microphone.",
                             owner: window)
    check(ShareNotice.active(note, owner: desktop, sharing: true, mirror: false) == nil,
          "failure: an unrelated Virtual Desktop never shows the window share’s microphone warning")
    check(ShareNotice.active(note, owner: window, sharing: true, mirror: true) == nil,
          "failure: Mirror never shows an earlier share’s note")
    check(ShareNotice.active(note, owner: nil, sharing: true, mirror: false) == nil,
          "failure: a retired share leaves no warning")
    check(LiveShareNote.retired(note, keepingPicker: nil) == nil,
          "failure: retirement drops the note")
    let picker = ObjectIdentifier(NSObject())
    let kept = LiveShareNote.retired(note, keepingPicker: picker)
    check(kept?.owner == .picker(picker) && ShareNotice.active(kept, owner: desktop, sharing: true, mirror: false) == nil,
          "failure: a kept picker may carry it, but the Virtual Desktop still never shows it")
    check(ShareNotice.active(LiveShareNote(text: "", owner: window), owner: window, sharing: true, mirror: false) == nil,
          "failure: an empty note leaves no warning")

    check(coordinatorSource.contains("retireScopedWindowNote(keepingPicker: keepConnection ? id : nil)"),
          "failure: Stop retires the note with the share")
    check(coordinatorSource.contains("if scopedShare == nil { retireScopedWindowNote() }"),
          "failure: ending a Virtual Desktop retires it too")
}

mainCase()
failureCase()
if failures > 0 { exit(1) }
print("share notice holds for the main path and the failure path")
