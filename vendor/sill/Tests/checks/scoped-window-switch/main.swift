import Foundation

var count = 0
var failures = 0
func check(_ condition: Bool, _ description: String) {
    count += 1
    if !condition {
        print("FAIL: \(description)")
        failures += 1
    }
}

let main: UInt32 = 41
let settings: UInt32 = 42
let extra: UInt32 = 43
let other: UInt32 = 231
let strip: UInt32 = 410
let helper: UInt32 = 520

func window(_ title: String?, pid: Int32 = 701, height: Double = 608) -> CatalogWindows.Window {
    .init(title: title, appName: "Fixture", bundleID: "example.fixture", pid: pid, layer: 0,
          width: 600, height: height)
}

let candidates = [
    main: window(nil), settings: window("Settings"), extra: window("Document"),
    other: window("Other", pid: 171), strip: window(nil, height: 30), helper: window("LayerProbeParent"),
]
func listed(_ ids: [UInt32], sameLaunch: Bool = true) -> Set<UInt32> {
    Set(ids.filter {
        candidates[$0].map { CatalogWindows.scopedSibling($0, ownPID: 999, pid: 701, sameLaunch: sameLaunch) } == true
    })
}

let all = [main, settings, extra, other, strip, helper]
check(listed(all) == [main, settings, extra], "only the shared app's real listable windows qualify, including untitled ones")
check(listed(all, sameLaunch: false).isEmpty, "a recycled PID cannot supply a window")

var follow = CatalogWindows.ScopedFollow()
check(follow.observe(order: [main], listed: listed([main]), active: main) == nil, "the opening baseline does not follow")
check(follow.observe(order: [other, strip, helper, settings, main], listed: listed(all), active: main) == settings,
      "a newly visible sibling is followed with no click or AX evidence")
check(follow.observe(order: [settings, main], listed: [main], active: main) == nil, "a catalog omission cannot create a follow")
check(follow.observe(order: [settings, main], listed: listed(all), active: main) == nil, "the catalog recovering does not flap")
check(follow.observe(order: [main], listed: listed(all), active: main) == nil, "an off-screen retained ID is absent")
check(follow.observe(order: [settings, main], listed: listed(all), active: main) == settings,
      "the retained Settings ID can be newly on screen again")
follow.switched(from: settings)
check(follow.observe(order: [settings, main], listed: listed(all), active: main) == nil,
      "restacking the previous window does not automatically reverse a switch")
check(CatalogWindows.siblingAdvanced(front: settings, atClick: [main, settings], eligible: listed(all), becameFocused: false),
      "a click can advance the previous window while it is still suppressed for visibility follow")
check(follow.observe(order: [main], listed: listed(all), active: main) == nil
      && follow.observe(order: [settings, main], listed: listed(all), active: main) == settings,
      "seeing Settings close clears suppression so Settings can be followed when reopened")
check(!CatalogWindows.canFollowScopedWindow(routesInputToField: true, hasAttachedDialog: false)
      && !CatalogWindows.canFollowScopedWindow(routesInputToField: false, hasAttachedDialog: true)
      && CatalogWindows.canFollowScopedWindow(routesInputToField: false, hasAttachedDialog: false),
      "typing and attached dialogs block automatic follow")
check(follow.observe(order: [settings, extra, main], listed: listed(all), active: main) == extra,
      "another newly visible sibling can be followed even behind an existing one")
follow.switched(from: main)
check(follow.fallback(order: [settings, main], active: extra) == main, "closing returns to the most recent live selection")
check(follow.fallback(order: [], active: extra) == nil, "closing without a replacement yields no window")
_ = follow.observe(order: [main, settings], listed: listed(all), active: extra)
follow.switched(from: extra, closing: true)
check(follow.observe(order: [extra, main, settings], listed: listed(all), active: main) == extra,
      "closing and falling back does not suppress a later reopen of the same window")

let hello = Hello(protocol: SillProtocol.current)
let legacy = CatalogWindows.ScopedSwitchMode(live: hello.scopedWindowSwitch == 1, legacy: true)
let disabled = CatalogWindows.ScopedSwitchMode(live: false, legacy: false)
let live = CatalogWindows.ScopedSwitchMode(live: true, legacy: true)
let grantID = UUID()
let scope = live.scope(grantID)!
check(legacy == .reconnect && legacy.scope(grantID) == nil
      && !legacy.acceptsPick(settings, active: main, listed: listed(all)), "legacy follow reconnects and never advertises live pick")
check(disabled == .disabled && disabled.scope(grantID) == nil, "a peer without either capability receives no new field")
check(live == .live && live.acceptsPick(settings, active: main, listed: listed(all)), "the opted-in peer selects a live rebind")
check(!live.acceptsPick(main, active: main, listed: listed(all))
      && !live.acceptsPick(other, active: main, listed: listed(all))
      && !live.acceptsPick(strip, active: main, listed: listed(all))
      && !live.acceptsPick(settings, active: main, listed: listed(all, sameLaunch: false)), "active, foreign, helper and relaunched picks are refused")

var scopeList = WindowList(macName: "Fixture", windows: [], active: .window(main))
scopeList.scopedWindow = true
scopeList.scopedWindowSwitch = scope
check(ScopedWindowSwitch.pictureScope(in: scopeList, paired: false) == nil
      && ScopedWindowSwitch.pictureScope(in: scopeList, paired: true) == scope,
      "the iPad admits the picture scope only on its paired connection")

let payload = ScopedWindowSwitch.encode(Wire.encode(StreamSource.window(settings)), scope: scope)
check(ScopedWindowSwitch.selection(payload, scope: scope) == settings, "kind 6 carries the existing window source and live scope")
check(ScopedWindowSwitch.selection(Wire.encode(StreamSource.window(settings)), scope: scope) == nil
      && ScopedWindowSwitch.selection(payload, scope: UUID().uuidString.lowercased()) == nil
      && ScopedWindowSwitch.selection(ScopedWindowSwitch.encode(Wire.encode(StreamSource.desktop), scope: scope), scope: scope) == nil,
      "unstamped, stale and Desktop requests are refused")

let publication = ScopedPublication()
let connection = ObjectIdentifier(NSObject.self)
let stranger = ObjectIdentifier(NSString.self)
let before = ScopedPublication.Grant(generation: grantID, recipient: connection, clipboard: true,
                                     microphone: true, control: true, appAudio: true)
publication.prepare(before)
check(publication.activate(grantID) && publication.allows(.frame, to: connection, generation: grantID),
      "the original grant is streaming to its recipient")
let nextID = UUID()
let after = ScopedPublication.Grant(generation: nextID, recipient: connection, clipboard: before.clipboard,
                                    microphone: before.microphone, control: before.control, appAudio: before.appAudio)
check(publication.revoke(grantID), "the old generation is retired")
publication.prepare(after)
check(!publication.allows(.frame, to: connection, generation: nextID), "prepared capture is private until publication")
check(publication.activate(nextID) && publication.allows(.frame, to: connection, generation: nextID)
      && !publication.allows(.frame, to: connection, generation: grantID)
      && !publication.allows(.frame, to: stranger, generation: nextID),
      "the live picture rotates generations on the same recipient connection")
let click = InputEvent.pointer(.leftUp, x: 0.25, y: 0.75)
let stampedClick = ScopedWindowSwitch.encode(Wire.encode(click), scope: scope)
check(Wire.decode(InputEvent.self, from: stampedClick) == click && ScopedWindowSwitch.matches(stampedClick, scope: scope),
      "a stamped click still decodes as the existing kind 8 input")
check(!ScopedWindowSwitch.matches(stampedClick, scope: live.scope(nextID)!)
      && ScopedWindowSwitch.selection(payload, scope: live.scope(nextID)!) == nil,
      "old input and picks cannot cross a rebind")

let reservation = UUID()
check(CatalogWindows.scopedRollbackReservation(nil, closing: false, wanted: true, windowLive: true) == nil
      && CatalogWindows.scopedRollbackReservation(reservation, closing: false, wanted: true, windowLive: true) == reservation,
      "preparation failure keeps the old grant, while a retired grant reserves a rebind")
check(CatalogWindows.scopedRollbackReservation(reservation, closing: true, wanted: true, windowLive: true) == nil
      && CatalogWindows.scopedRollbackReservation(reservation, closing: false, wanted: false, windowLive: true) == nil
      && CatalogWindows.scopedRollbackReservation(reservation, closing: false, wanted: true, windowLive: false) == nil,
      "closed, cancelled and vanished windows cannot be restored")

func rollbackDecision(id: UInt32 = main, pid: Int32 = 701, launchMatches: Bool = true,
                      onScreen: Bool = true, boundsMatch: Bool = true, title: String = "Edited",
                      original: UInt32? = main) -> ExactWindowGrant.Decision {
    let requiredTitle = ExactWindowGrant.requiredTitle("Document", windowID: main, restoring: original)
    let candidate = window(title, pid: pid)
    var facts = ExactWindowFacts(locked: false, routeCurrent: true, captureAllowed: true,
                                 ownerTerminated: false, ownerHidden: false, launchMatches: launchMatches,
                                 exactOnScreen: false, exactOffScreen: false, retitled: false,
                                 replaced: false, boundsMatch: false)
    facts.observe(windowID: id, pid: candidate.pid, title: title, onScreen: onScreen,
                  pickedID: main, pickedPID: 701, requiredTitle: requiredTitle,
                  listed: CatalogWindows.lists(candidate, ownPID: 999), liveBoundsMatch: boundsMatch)
    return ExactWindowGrant.decide(facts, lastAttempt: true)
}

check(rollbackDecision() == .grant
      && CatalogWindows.matchesPick(window("Edited"), ownPID: 999, pid: 701,
                                    title: ExactWindowGrant.requiredTitle("Document", windowID: main, restoring: main)),
      "both rollback proofs admit the original window after a title change")
check(rollbackDecision(original: nil) == .refuse(.retitled)
      && rollbackDecision(original: settings) == .refuse(.retitled),
      "a new selection or a reservation for another window still requires the disclosed title")
check(rollbackDecision(id: settings) == .refuse(.vanished)
      && rollbackDecision(pid: 702) == .refuse(.vanished)
      && rollbackDecision(launchMatches: false) == .refuse(.vanished)
      && rollbackDecision(onScreen: false) == .refuse(.vanished)
      && rollbackDecision(title: "LayerProbe") == .refuse(.vanished)
      && rollbackDecision(boundsMatch: false) == .refuse(.bounds),
      "rollback still requires the original id, process launch, visible listable window, and live bounds")

check(!ScopedPublication.cutsConnection(windowSwitch: false, keepConnection: true, retainForLock: false)
      && !ScopedPublication.cutsConnection(windowSwitch: false, keepConnection: false, retainForLock: true)
      && ScopedPublication.cutsConnection(windowSwitch: false, keepConnection: false, retainForLock: false)
      && ScopedPublication.cutsConnection(windowSwitch: true, keepConnection: false, retainForLock: false),
      "mic pairing survives a kept connection and is revoked on either actual cut")
check(publication.revoke(nextID)
      && !publication.allows(.microphone, to: connection, generation: nextID),
      "retiring a publication cuts microphone admission even on the same connection")
let rollbackID = UUID()
publication.prepare(.init(generation: rollbackID, recipient: connection, clipboard: true, microphone: true))
check(publication.activate(rollbackID)
      && publication.allows(.microphone, to: connection, generation: rollbackID)
      && !publication.allows(.microphone, to: connection, generation: nextID),
      "microphone admission returns on the rollback generation alone")

let preparation = ScopedGrantPreflight(replacing: true)
var liveNote: String? = "Live window note"
var restoreCancelled = false
preparation.report(nil) { liveNote = $0 }
preparation.report("Terminal input unavailable") { liveNote = $0 }
check(!preparation.commit(if: false) { restoreCancelled = true }
      && liveNote == "Live window note" && !restoreCancelled,
      "an abandoned replacement keeps the live note and previous iTerm restore")
let blocksNonTerminal = ScopedGrantPreflight.terminalFailureBlocksGrant(
    askPermission: false, hadTerminalInput: true, provenTerminal: false)
check(preparation.commit(if: !blocksNonTerminal) { restoreCancelled = true } && restoreCancelled,
      "a non-terminal iTerm sibling can commit with scoped pointer control and no terminal route")
check(ScopedGrantPreflight.terminalFailureBlocksGrant(askPermission: false, hadTerminalInput: true, provenTerminal: true)
      && ScopedGrantPreflight.terminalFailureBlocksGrant(askPermission: true, hadTerminalInput: false, provenTerminal: false),
      "a proven terminal with a failed binding preserves the prior route, and a manual terminal grant can retry")

// The coordinator is the live wiring for the pure decisions above. Check this order without
// asking AX, ScreenCaptureKit, or the encoder to touch the Mac.
let coordinator = try String(contentsOfFile: "Sources/SillHost/StreamCoordinator.swift", encoding: .utf8)
func section(from start: String, to end: String) -> Substring {
    guard let start = coordinator.range(of: start),
          let end = coordinator.range(of: end, range: start.upperBound..<coordinator.endIndex) else { return "" }
    return coordinator[start.lowerBound..<end.lowerBound]
}
func ordered(_ steps: [String], in section: Substring) -> Bool {
    var rest = section
    for step in steps {
        guard let match = rest.range(of: step) else { return false }
        rest = rest[match.upperBound...]
    }
    return true
}

check(ordered(["Self.proveExactWindow(", "ITermSessionInput.resolve(", "sizer.scopedElement(for: window",
               "stopScopedShare(windowSwitch: false, keepConnection: true, replacingWith: choice.id)",
               "await capture.stop()", "try await startPipeline(", "publication.activate(startup)"],
              in: section(from: "private func performScopedGrant", to: "package func stopScopedShare")),
      "the verified and resolved target retires the live grant immediately before capture and activation")
check(ordered(["self.scopedWindowSwitchHellos[id] = connection", "self.sendScopedCatalog()", "self.encoder?.requestKeyframe()"],
              in: section(from: "if hello.scopedWindowSwitch ==", to: "if hello.scopedScroll ==")),
      "a late hello publishes the new scope before asking for a static keyframe")
let followRefresh = section(from: "private func refreshScopedWindows", to: "private func startScopedSiblingSwitch")
check(!followRefresh.contains("follow.suppressed") && followRefresh.contains("CatalogWindows.siblingAdvanced"),
      "click-time follow uses a changed front window independently of visibility suppression")
check(ordered(["mode == .live, let appeared", "canFollowScopedWindow(share)", "return self.canFollowScopedWindow(share)"],
              in: followRefresh),
      "visibility follow checks editing and dialogs when queued and before replacement")

print("scoped-window-switch: \(count) checks, \(failures) failed")
exit(failures == 0 ? 0 : 1)
