import Foundation

// Inert check of the approved phone's Space switch under Mirror control: the production wire
// types, the production rule and the production session, with no display, socket, AX or person.

var passed = 0
var failed = 0
func check(_ condition: @autoclosure () -> Bool, _ label: String) {
    if condition() { passed += 1 } else { failed += 1; print("FAIL \(label)") }
}
func data(_ json: String) -> Data { Data(json.utf8) }
func json(_ object: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: object) }
func u() -> String { UUID().uuidString.lowercased() }

let R = "1a2b3c4d-5e6f-4a7b-8c9d-0e1f2a3b4c5d"
let N = "2b3c4d5e-6f70-4b8c-9dae-1f2a3b4c5d6e"
let D = "4d5e6f70-8192-4dae-bfc0-3b4c5d6e7f80"
let P = "5e6f7081-92a3-4ebf-80d1-4c5d6e7f8091"
let C = "6f708192-a3b4-4fc0-91e2-5d6e7f809102"

// MARK: The offer's consent marker (kind 2)

let base = ViewerMirrorState.Spaces(revision: R, current: "2", ids: ["1", "2"])
check(base.valid, "the plain offer is valid")
check(base.consentSwitch == nil, "the plain offer carries no marker")
let marked = base.withConsentSwitch(1)
check(marked.valid, "the marker 1 is valid")
check(marked.withConsentSwitch(nil) == base, "dropping the marker gives the plain offer")
check(!base.withConsentSwitch(0).valid, "marker 0 is invalid")
check(!base.withConsentSwitch(2).valid, "marker 2 is invalid")
check(!base.withConsentSwitch(-1).valid, "a negative marker is invalid")
check(Wire.decode(ViewerMirrorState.Spaces.self, from: Wire.encode(marked)) == marked, "the marked offer round-trips")
let plainKeys = ((try? JSONSerialization.jsonObject(with: Wire.encode(base))) as? [String: Any]).map { Set($0.keys) }
check(plainKeys == ["revision", "current", "ids"], "no marker key is written when there is none")
let markedKeys = ((try? JSONSerialization.jsonObject(with: Wire.encode(marked))) as? [String: Any])
check(markedKeys?["consentSwitch"] as? Int == 1, "the marker is written as 1")
// Older peers: an unknown key is ignored, a missing one is nil.
check(Wire.decode(ViewerMirrorState.Spaces.self,
                  from: data(#"{"revision":"\#(R)","current":"2","ids":["1","2"],"future":true}"#)) == base,
      "a future key is ignored")
check(Wire.decode(ViewerMirrorState.Spaces.self,
                  from: data(#"{"revision":"\#(R)","current":"2","ids":["1","2"],"consentSwitch":"1"}"#)) == nil,
      "a marker of the wrong type does not decode")

// The marker rides only a live grant: granted consent with its scope.
let display = ViewerMirrorState.Display(id: D, name: "Fixture display")
func mirror(spaces: ViewerMirrorState.Spaces?, consent: MirrorControlConsent?, scope: String?) -> ViewerMirrorState {
    ViewerMirrorState(displays: [display], display: D, canControl: true, controlScope: scope,
                      spaces: spaces, pictureScope: P, controlConsent: consent)
}
let granted = MirrorControlConsent(phase: .granted, request: R)
check(mirror(spaces: marked, consent: granted, scope: C).valid, "the marker beside a live grant is valid")
check(!mirror(spaces: marked, consent: .init(phase: .pending, request: R), scope: nil).valid,
      "the marker beside a pending consent is invalid")
check(!mirror(spaces: marked, consent: granted, scope: nil).valid, "the marker without the live scope is invalid")
check(!mirror(spaces: marked, consent: nil, scope: nil).valid, "the marker without a consent is invalid")
check(mirror(spaces: base, consent: granted, scope: C).valid, "a live grant without the marker is valid")

// MARK: The exact request (kind 28)

let exact: [String: Any] = ["gesture": "selectSpace", "space": "7", "spaceRevision": R, "scopedWindowSwitch": C]
check(MirrorSpaceSwitchPolicy.request(json(exact), scope: C)
        == MirrorSpaceSwitchPolicy.Request(space: "7", spaceRevision: R), "the exact request is taken")
check(MirrorSpaceSwitchPolicy.request(data(#"{"spaceRevision":"\#(R)","scopedWindowSwitch":"\#(C)","space":"7","gesture":"selectSpace"}"#), scope: C) != nil,
      "member order does not matter")
var refusedRequests: [(String, Data)] = []
for key in exact.keys {
    var missing = exact
    missing[key] = nil
    refusedRequests.append(("without \(key)", json(missing)))
}
refusedRequests += [
    ("an extra key", json(exact.merging(["fingers": 3]) { $1 })),
    ("an extra null key", json(exact.merging(["workspaceDisplay": NSNull()]) { $1 })),
    ("selectWorkspace", json(exact.merging(["gesture": "selectWorkspace"]) { $1 })),
    ("another gesture", json(exact.merging(["gesture": "swipeUp"]) { $1 })),
    ("a capitalized gesture", json(exact.merging(["gesture": "SelectSpace"]) { $1 })),
    ("space 0", json(exact.merging(["space": "0"]) { $1 })),
    ("a negative space", json(exact.merging(["space": "-1"]) { $1 })),
    ("a padded space", json(exact.merging(["space": "07"]) { $1 })),
    ("a fractional space", json(exact.merging(["space": "1.5"]) { $1 })),
    ("a numeric space", json(exact.merging(["space": 7]) { $1 })),
    ("a space past UInt64", json(exact.merging(["space": "18446744073709551616"]) { $1 })),
    ("an uppercase revision", json(exact.merging(["spaceRevision": R.uppercased()]) { $1 })),
    ("a non-UUID revision", json(exact.merging(["spaceRevision": "stale"]) { $1 })),
    ("a numeric revision", json(exact.merging(["spaceRevision": 7]) { $1 })),
    ("another scope", json(exact.merging(["scopedWindowSwitch": N]) { $1 })),
    ("a numeric scope", json(exact.merging(["scopedWindowSwitch": 7]) { $1 })),
    ("a null scope", json(exact.merging(["scopedWindowSwitch": NSNull()]) { $1 })),
    ("not an object", data("[1,2,3]")),
    ("not JSON", data("selectSpace")),
]
// Exact keys and values, only whitespace past the bound: the size is refused before the parse.
let spaced = String(repeating: " ", count: MirrorSpaceSwitchPolicy.maxPayloadBytes)
    + #"{"gesture":"selectSpace","space":"7","spaceRevision":"\#(R)","scopedWindowSwitch":"\#(C)"}"#
check(MirrorSpaceSwitchPolicy.request(data(spaced), scope: C) == nil, "the request is refused past 512 bytes")
for (name, payload) in refusedRequests {
    check(MirrorSpaceSwitchPolicy.request(payload, scope: C) == nil, "the request is refused: \(name)")
}
// A payload of exactly the bound, with no room for anything else, is still judged by its keys.
check(MirrorSpaceSwitchPolicy.request(json(exact), scope: C) != nil, "a short exact request stays under the bound")

// MARK: May it start

func exactStart() -> MirrorSpaceSwitchPolicy.Start {
    var start = MirrorSpaceSwitchPolicy.Start()
    start.authorized = true
    start.offerRevision = R
    start.spaceRevision = R
    start.listed = true
    start.current = false
    start.running = false
    return start
}
check(MirrorSpaceSwitchPolicy.refusal(exactStart()) == nil, "the exact start is admitted")
let startRefusals: [(String, (inout MirrorSpaceSwitchPolicy.Start) -> Void, MirrorSpaceSwitchPolicy.Refusal)] = [
    ("not authorized", { $0.authorized = false }, .notAuthorized),
    ("no offer", { $0.offerRevision = nil }, .staleRevision),
    ("another revision", { $0.spaceRevision = N }, .staleRevision),
    ("no revision", { $0.spaceRevision = nil }, .staleRevision),
    ("unlisted", { $0.listed = false }, .unlistedDesktop),
    ("current", { $0.current = true }, .currentDesktop),
    ("already switching", { $0.running = true }, .alreadySwitching),
]
for (name, mutate, refusal) in startRefusals {
    var start = exactStart()
    mutate(&start)
    check(MirrorSpaceSwitchPolicy.refusal(start) == refusal,
          "start refused: \(name) (\(MirrorSpaceSwitchPolicy.refusal(start)?.rawValue ?? "admitted"))")
}

// MARK: May it resume

func exactResume() -> MirrorSpaceSwitchPolicy.Resume {
    var resume = MirrorSpaceSwitchPolicy.Resume()
    resume.switched = true
    resume.wanted = "7"
    resume.fresh = "7"
    resume.desktopsBefore = ["1", "2", "3"]
    resume.desktopsAfter = ["1", "2", "3"]
    resume.transitionsSinceStart = 1
    resume.sameConnection = true
    resume.sameEpoch = true
    resume.sameDisplay = true
    resume.sameBounds = true
    resume.sameLock = true
    resume.foreground = true
    resume.paired = true
    resume.accessibility = true
    resume.captureAllowed = true
    resume.ownerCurrent = true
    resume.noLocalPrompt = true
    resume.requestStillSuspended = true
    resume.scopeGone = true
    resume.withinDeadline = true
    return resume
}
check(MirrorSpaceSwitchPolicy.refusal(exactResume()) == nil, "the exact resume is admitted")
let resumeRefusals: [(String, (inout MirrorSpaceSwitchPolicy.Resume) -> Void, MirrorSpaceSwitchPolicy.Refusal)] = [
    ("past the deadline", { $0.withinDeadline = false }, .timedOut),
    ("the switch failed", { $0.switched = false }, .switchFailed),
    ("a stop or replacement", { $0.requestStillSuspended = false }, .requestChanged),
    ("the old scope is back", { $0.scopeGone = false }, .scopePresent),
    ("another connection", { $0.sameConnection = false }, .connectionChanged),
    ("another picture", { $0.sameEpoch = false }, .pictureChanged),
    ("another display", { $0.sameDisplay = false }, .displayChanged),
    ("moved bounds", { $0.sameBounds = false }, .displayChanged),
    ("another lock", { $0.sameLock = false }, .lockChanged),
    ("background", { $0.foreground = false }, .backgrounded),
    ("unpaired", { $0.paired = false }, .unpaired),
    ("no Accessibility", { $0.accessibility = false }, .noAccessibility),
    ("no Screen Recording", { $0.captureAllowed = false }, .captureLost),
    ("not the owner", { $0.ownerCurrent = false }, .ownerChanged),
    ("a local prompt", { $0.noLocalPrompt = false }, .promptShowing),
    ("the desktop is not read", { $0.fresh = nil }, .desktopUnreadable),
    ("another desktop", { $0.fresh = "8" }, .wrongDesktop),
    ("the desktop list changed", { $0.desktopsAfter = ["1", "2", "3", "4"] }, .desktopListChanged),
    ("a Space was added and removed", { $0.desktopsAfter = ["1", "2", "3"] ; $0.fresh = "7"; $0.transitionsSinceStart = 2 }, .secondTransition),
    ("no transition proved", { $0.transitionsSinceStart = 0 }, .secondTransition),
]
for (name, mutate, refusal) in resumeRefusals {
    var resume = exactResume()
    mutate(&resume)
    check(MirrorSpaceSwitchPolicy.refusal(resume) == refusal,
          "resume refused: \(name) (\(MirrorSpaceSwitchPolicy.refusal(resume)?.rawValue ?? "admitted"))")
}
let started = ContinuousClock.now
check(MirrorSpaceSwitchPolicy.deadline(startedAt: started) == started + .seconds(10), "the wait is ten seconds")
check(MirrorSpaceSwitchPolicy.hostWait == .seconds(10), "the wait is the contract's")

// MARK: The session's suspension (wiring)

let session = HostViewerModeSession(mirrorControlConsent: true)
let displayID = u()
func mirrorState(consent: MirrorControlConsent?, scope: String? = nil) -> ViewerMirrorState {
    ViewerMirrorState(displays: [.init(id: displayID, name: "Fixture")], display: displayID,
                      canControl: true, controlScope: scope, pictureScope: u(), controlConsent: consent)
}
_ = session.offer([.mirror], at: 1, mirror: mirrorState(consent: nil))
let selectRequest = ViewerModeRequest(generation: session.offerGeneration, mode: .mirror, display: displayID)
guard let selection = session.begin(selectRequest, at: 1), session.activate(selection) else {
    fatalError("the Mirror selection must begin")
}
// The activation list carries the live Mirror state; the marked ask reads it from there.
_ = session.offer([.mirror], at: 1, mirror: mirrorState(consent: nil))
let markedRequest = ViewerModeRequest(generation: session.offerGeneration, mode: .mirror, display: displayID,
                                      control: false, mirrorControlConsent: MirrorControl.generation)
guard let successor = session.beginMirrorControl(markedRequest, at: 1) else {
    fatalError("the marked ask must be consumed")
}
check(session.mirrorControlState == MirrorControlConsent(phase: .pending, request: markedRequest.generation),
      "the consumed ask is a pending consent")
check(session.mirrorControlSuspended == nil, "nothing is suspended before a switch")
check(session.suspendMirrorControlForSwitch() == nil, "a pending consent cannot be suspended")
_ = session.sentMirrorControlPending(ViewerModeState(
    generation: successor, offered: [.mirror], active: .mirror,
    mirror: mirrorState(consent: .init(phase: .pending, request: markedRequest.generation))))
check(session.awaitingMirrorControlConsent(request: markedRequest.generation), "the pending question reached the socket")
check(session.approveMirrorControl(markedRequest.generation, at: 1) != nil, "the exact pending ask is granted")
check(session.mirrorControlGranted, "the consent is granted")

check(session.suspendMirrorControlForSwitch() == markedRequest.generation, "a grant is suspended for the switch")
check(session.mirrorControlSuspended == markedRequest.generation, "the suspension names the same request")
check(session.mirrorControlState == MirrorControlConsent(phase: .pending, request: markedRequest.generation),
      "the suspended grant is published pending with the same request")
check(session.mirrorControlGranted, "the suspension keeps the Mac's decision underneath")
check(session.suspendMirrorControlForSwitch() == nil, "one suspension at a time")
check(!session.resumeMirrorControlForSwitch(request: N), "another request never resumes it")
check(session.resumeMirrorControlForSwitch(request: markedRequest.generation), "the same request resumes it")
check(session.mirrorControlSuspended == nil, "the suspension is gone")
check(session.mirrorControlState?.phase == .granted, "the consent is granted again")
check(!session.resumeMirrorControlForSwitch(request: markedRequest.generation), "a late second resume grants nothing")

// A promoted viewer's Stop that names the list from before pending is refused by the session,
// so the suspension stays: the coordinator routes such a Stop to the running-switch check
// (mirror-handover reads that branch) instead of the watcher branch.
let listBeforeSwitch = session.offerGeneration
_ = session.suspendMirrorControlForSwitch()
let staleStop = ViewerModeRequest(generation: listBeforeSwitch, mode: .mirror, display: displayID, control: false)
check(!session.regrantMirrorControl(staleStop, at: 1), "an old-list Stop is refused while a switch runs")
check(session.mirrorControlSuspended == markedRequest.generation, "so the suspension survives it")
check(session.resumeMirrorControlForSwitch(request: markedRequest.generation), "and the switch still resumes")
let currentStop = ViewerModeRequest(generation: session.offerGeneration, mode: .mirror, display: displayID, control: false)
check(session.regrantMirrorControl(currentStop, at: 1), "a Stop naming the new list ends it")

// A stop clears the suspension with the consent; a replacement selection does too.
_ = session.suspendMirrorControlForSwitch()
session.revokeMirrorControl()
check(session.mirrorControlSuspended == nil && session.mirrorControlState == nil, "a stop clears both")

print("mirror-space-switch: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }
