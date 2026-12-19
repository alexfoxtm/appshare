import Foundation

// One main case and one failure case for the local chooser: the destination kept across a
// refresh (ScopedShareWindow.swift, SendFileWindow.swift) and the window labels it shows.

var failures = 0
func check(_ passes: Bool, _ name: String) {
    if passes { print("ok \(name)") } else { failures += 1; print("FAIL \(name)") }
}

func window(_ id: UInt32, _ app: String, _ title: String,
            _ width: Int = 0, _ height: Int = 0) -> WindowChoiceLabels.Window {
    .init(id: id, app: app, title: title, width: width, height: height)
}

// main: an unchanged catalog keeps the exact choice, unique windows keep their compact label,
// and colliding windows gain a number that stays with the ID when the catalog reverses.
func mainCase() {
    let oneObject = NSObject(), twoObject = NSObject()
    let one = ObjectIdentifier(oneObject)
    let two = ObjectIdentifier(twoObject)
    check(PickerRetention.retained(one, choices: [two, one], firstLook: false) == one,
          "main: a reordered list keeps the exact choice")
    check(PickerRetention.retained(nil, choices: [one], firstLook: true) == one,
          "main: the first look still preselects a sole viewer")

    check(WindowChoiceLabels.make([window(11, "Safari", "Review")])[11]
            == WindowChoiceLabels.Label(title: "Safari — Review", ambiguous: false),
          "main: one window keeps the compact app and title")
    check(WindowChoiceLabels.make([window(12, "Notes", "")])[12]?.title == "Notes — Untitled Window",
          "main: a blank title reads Untitled Window")

    let windows = [window(31, "Preview", "Review", 800, 600),
                   window(30, "Preview", "Review", 1024, 768),
                   window(32, "Preview", "Review")]
    let ordered = WindowChoiceLabels.make(windows)
    let reversed = WindowChoiceLabels.make(Array(windows.reversed()))
    check(Set(ordered.values.map(\.title)).count == 3 && ordered.values.allSatisfy(\.ambiguous),
          "main: same-app same-title windows get distinct labels")
    check(windows.allSatisfy { ordered[$0.id]?.title.contains("(#\($0.id))") == true },
          "main: each colliding label carries its own window number")
    check(reversed == ordered, "main: reversing the catalog keeps each ID paired with its number")
    check(ordered[31]?.title.contains("800×600") == true && ordered[32]?.title.contains("×") == false,
          "main: a known size helps identify a window; an unknown one is left out")

    let untitled = WindowChoiceLabels.make([window(41, "Notes", ""), window(42, "Notes", "")])
    check(untitled[41]?.title != untitled[42]?.title && untitled.values.allSatisfy(\.ambiguous),
          "main: two untitled windows of one app are told apart")
}

// failure: a destination that vanished must not hand its decision or its options to another
// device, and a multi-device chooser must start with nothing picked.
func failureCase() {
    let goneObject = NSObject(), sameObject = NSObject()
    let gone = ObjectIdentifier(goneObject)
    let sameName = ObjectIdentifier(sameObject)
    check(PickerRetention.retained(gone, choices: [sameName], firstLook: false) == nil,
          "failure: a vanished destination is cleared, not replaced by another")
    check(PickerRetention.retained(gone, choices: [sameName], firstLook: true) == nil,
          "failure: even a first look never replaces a vanished destination")
    check(PickerRetention.retained(nil, choices: [gone, sameName], firstLook: true) == nil,
          "failure: a multi-device first look starts unselected")

    var grants = ScopedShareGrants(pointer: true, terminal: true, clipboard: true,
                                   microphone: true, defaultInput: true, appAudio: true)
    grants.resetOptional()
    check(grants.pointer && !grants.terminal && !grants.clipboard && !grants.microphone
            && !grants.defaultInput && !grants.appAudio,
          "failure: a lost destination keeps no optional grant")

    // The choosers must use those rules where they keep or change a selection.
    let mac = (try? String(contentsOfFile: "Sources/SillMenuBar/ScopedShareWindow.swift", encoding: .utf8)) ?? ""
    let file = (try? String(contentsOfFile: "Sources/SillMenuBar/SendFileWindow.swift", encoding: .utf8)) ?? ""
    check(mac.contains("PickerRetention.retained(recipientID") && mac.contains("grants.resetOptional()")
            && mac.contains("PickerRetention.retained(windowID"),
          "failure: Share Window keeps its recipient through the shared rule and drops grants")
    check(file.contains("PickerRetention.retained(selectedID") && file.contains("(detail)"),
          "failure: Send File keeps its recipient through the shared rule and names it fully at Send")
}

// live: the Send File window stays open while devices come and go, so the list is read again after
// the first look: an exact pick survives, a late sole device is listed but never preselected, and a
// device that leaves clears the pick instead of handing it to another.
func liveCase() {
    let goneObject = NSObject(), keptObject = NSObject()
    let gone = ObjectIdentifier(goneObject)
    let kept = ObjectIdentifier(keptObject)
    var picked: ObjectIdentifier? = PickerRetention.retained(nil, choices: [], firstLook: true)
    check(picked == nil, "live: an empty first look picks nothing")
    picked = PickerRetention.retained(picked, choices: [kept], firstLook: false)
    check(picked == nil, "live: a device that connects after the first look is listed, not preselected")
    picked = kept
    picked = PickerRetention.retained(picked, choices: [gone, kept], firstLook: false)
    check(picked == kept, "live: another device connecting keeps the pick")
    picked = PickerRetention.retained(picked, choices: [gone], firstLook: false)
    check(picked == nil, "live: the picked device leaving clears it rather than picking the other")

    // The window must read the list again while it is open, and its empty state must not send
    // people to Refresh for a device that is already connected.
    let file = (try? String(contentsOfFile: "Sources/SillMenuBar/SendFileWindow.swift", encoding: .utf8)) ?? ""
    check(file.contains("onReceive") || file.contains("onChange"),
          "live: Send File re-reads the list while its window is open")
    check(!file.contains("then click Refresh"),
          "live: its empty state does not ask for a Refresh to see a device")
}

// busy: the chooser stays open while another share starts and ends, so Share Window follows it and
// a refusal never shows a note from an earlier share.
func busyCase() {
    let earlier = "Earlier share note"
    check(!ScopedShareAvailability.ready(window: true, recipient: true, sharing: true),
          "busy: a live share disables Share Window even with both choices")
    check(ScopedShareAvailability.ready(window: true, recipient: true, sharing: false),
          "busy: Share Window comes back when the live share ends, with the chooser still open")
    check(!ScopedShareAvailability.ready(window: false, recipient: true, sharing: false)
            && !ScopedShareAvailability.ready(window: true, recipient: false, sharing: false),
          "busy: a missing window or device still disables Share Window")

    check(ScopedShareAvailability.warning(sharing: true, failure: earlier) == ScopedShareAvailability.alreadySharing,
          "busy: a live share's warning wins over an earlier note")
    check(ScopedShareAvailability.alreadySharing.contains("already running")
            && ScopedShareAvailability.alreadySharing.contains("Stop Sharing"),
          "busy: the warning says a share is running and how to stop it")
    check(ScopedShareAvailability.warning(sharing: false, failure: nil) == nil,
          "busy: nothing warns once the share ends and no click failed")

    // A click refused because a share started shows the live warning, and leaves no note behind.
    let refused = ScopedShareAvailability.refusal(sharing: true, lastNote: earlier)
    check(refused == nil, "busy: a refusal during a live share keeps no earlier note")
    check(ScopedShareAvailability.warning(sharing: true, failure: refused) == ScopedShareAvailability.alreadySharing,
          "busy: the refusal still explains the live share")
    check(ScopedShareAvailability.warning(sharing: false, failure: refused) == nil,
          "busy: the refusal leaves nothing to show after the share ends")

    // An ordinary failure keeps this attempt's note, and falls back when there is none.
    check(ScopedShareAvailability.refusal(sharing: false, lastNote: earlier) == earlier,
          "busy: an ordinary failure keeps its own note")
    check(ScopedShareAvailability.refusal(sharing: false, lastNote: nil) == ScopedShareAvailability.unavailable,
          "busy: an ordinary failure with no note keeps the generic text")

    // One chooser across the share's life: open, another share starts, it ends.
    var sharing = false
    var failure: String?
    let opened = ScopedShareAvailability.ready(window: true, recipient: true, sharing: sharing)
    sharing = true
    let during = (ready: ScopedShareAvailability.ready(window: true, recipient: true, sharing: sharing),
                  warning: ScopedShareAvailability.warning(sharing: sharing, failure: failure))
    failure = ScopedShareAvailability.refusal(sharing: sharing, lastNote: earlier)
    sharing = false
    let after = (ready: ScopedShareAvailability.ready(window: true, recipient: true, sharing: sharing),
                 warning: ScopedShareAvailability.warning(sharing: sharing, failure: failure))
    check(opened && !during.ready && during.warning == ScopedShareAvailability.alreadySharing
            && after.ready && after.warning == nil,
          "busy: a share that starts while the chooser is open disables it and then frees it")
}

// refresh: the warning tells the person to Refresh, so a Refresh clears it, and a later failed
// Share sets it again.
func refreshCase() {
    let mac = (try? String(contentsOfFile: "Sources/SillMenuBar/ScopedShareWindow.swift", encoding: .utf8)) ?? ""
    var body = ""
    if let start = mac.range(of: "private func refresh() async {"),
       let end = mac.range(of: "private func label(for", range: start.upperBound..<mac.endIndex) {
        body = String(mac[start.upperBound..<end.lowerBound])
    }
    check(body.contains("failure = nil"), "refresh: Refresh clears the failure warning")
    check(mac.contains("failure = ScopedShareAvailability.refusal("),
          "refresh: a later failed Share sets the warning again")
}

mainCase()
failureCase()
liveCase()
busyCase()
refreshCase()
if failures > 0 { exit(1) }
print("picker choice holds for the main path, the failure path, a live list and a share that starts while the chooser is open")
