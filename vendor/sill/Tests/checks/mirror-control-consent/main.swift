import CoreGraphics
import Foundation

// Inert check of the Mac-approved Mirror control wire and rule. No display, socket, host or input:
// only values and the pure policy the coordinator calls.

var passed = 0
var failed = 0
func check(_ condition: @autoclosure () -> Bool, _ label: String) {
    if condition() { passed += 1 } else { failed += 1; print("FAIL \(label)") }
}
func data(_ json: String) -> Data { Data(json.utf8) }

let R = "1a2b3c4d-5e6f-4a7b-8c9d-0e1f2a3b4c5d"
let N = "2b3c4d5e-6f70-4b8c-9dae-1f2a3b4c5d6e"
let D = "4d5e6f70-8192-4dae-bfc0-3b4c5d6e7f80"
let P = "5e6f7081-92a3-4ebf-80d1-4c5d6e7f8091"
let C = "6f708192-a3b4-4fc0-91e2-5d6e7f809102"
let kA = Data("device-A".utf8), kB = Data("device-B".utf8)

// MARK: The consent object (kind 2)

check(MirrorControlConsent(phase: .offered).valid, "offered carries no request")
check(!MirrorControlConsent(phase: .offered, request: R).valid, "offered with a request is invalid")
check(MirrorControlConsent(phase: .pending, request: R).valid, "pending names its request")
check(MirrorControlConsent(phase: .granted, request: R).valid, "granted names its request")
check(!MirrorControlConsent(phase: .pending).valid, "pending without a request is invalid")
check(!MirrorControlConsent(phase: .pending, request: R.uppercased()).valid, "an uppercase request is invalid")
let offeredJSON = #"{"phase":"offered","version":1}"#
check(Wire.decode(MirrorControlConsent.self, from: data(offeredJSON)) == MirrorControlConsent(phase: .offered),
      "offered decodes from its two keys")
let offeredObject = (try? JSONSerialization.jsonObject(with: Wire.encode(MirrorControlConsent(phase: .offered))))
    as? [String: Any]
check(offeredObject.map { Set($0.keys) } == ["version", "phase"], "offered encodes its two keys only")
let pending = MirrorControlConsent(phase: .pending, request: R)
check(Wire.decode(MirrorControlConsent.self, from: Wire.encode(pending)) == pending, "pending round-trips")
check(MirrorControlConsent(phase: .pending, request: R) != MirrorControlConsent(phase: .granted, request: R),
      "the phase is part of identity")

// MARK: The marked kind 216 request

let ask = ViewerModeRequest(generation: R, mode: .mirror, display: D, control: false,
                            mirrorControlConsent: MirrorControl.generation)
check(ViewerModeRequest.parse(Wire.encode(ask)) == ask, "the exact ask round-trips")
check(ViewerModeRequest.parse(data(#"{"generation":"\#(R)","mode":"mirror","display":"\#(D)","control":false,"mirrorControlConsent":1}"#)) == ask,
      "the exact ask parses independent of member order")
check(ViewerModeRequest.parse(data(#"{"generation":"\#(R)","mode":"mirror","display":"\#(D)","control":false}"#))
          == ViewerModeRequest(generation: R, mode: .mirror, display: D, control: false),
      "the ordinary same-display request is unchanged")
check(ViewerModeRequest.parse(data(#"{"generation":"\#(R)","mode":"mirror","display":"\#(D)"}"#))
          == ViewerModeRequest(generation: R, mode: .mirror, display: D),
      "the ordinary display switch is unchanged")
let refused: [(String, String)] = [
    ("true", #"{"generation":"\#(R)","mode":"mirror","display":"\#(D)","control":true,"mirrorControlConsent":1}"#),
    ("no explicit false", #"{"generation":"\#(R)","mode":"mirror","display":"\#(D)","mirrorControlConsent":1}"#),
    ("null control", #"{"generation":"\#(R)","mode":"mirror","display":"\#(D)","control":null,"mirrorControlConsent":1}"#),
    ("no display", #"{"generation":"\#(R)","mode":"mirror","control":false,"mirrorControlConsent":1}"#),
    ("windows mode", #"{"generation":"\#(R)","mode":"windows","display":"\#(D)","control":false,"mirrorControlConsent":1}"#),
    ("marker 2", #"{"generation":"\#(R)","mode":"mirror","display":"\#(D)","control":false,"mirrorControlConsent":2}"#),
    ("marker true", #"{"generation":"\#(R)","mode":"mirror","display":"\#(D)","control":false,"mirrorControlConsent":true}"#),
    ("extra key", #"{"generation":"\#(R)","mode":"mirror","display":"\#(D)","control":false,"mirrorControlConsent":1,"singleWindow":1}"#),
    ("duplicate marker", #"{"generation":"\#(R)","mode":"mirror","display":"\#(D)","control":false,"mirrorControlConsent":1,"mirrorControlConsent":1}"#),
    ("uppercase generation", #"{"generation":"\#(R.uppercased())","mode":"mirror","display":"\#(D)","control":false,"mirrorControlConsent":1}"#),
]
for (name, json) in refused {
    check(ViewerModeRequest.parse(data(json)) == nil, "the ask is refused: \(name)")
}
let padded = #"{"generation":"\#(R)","mode":"mirror","display":"\#(D)","control":false,"mirrorControlConsent":1,"pad":""#
    + String(repeating: " ", count: 260) + #""}"#
check(ViewerModeRequest.parse(data(padded)) == nil, "the ask is refused past 256 bytes")

// MARK: The Mirror state's consent

let display = ViewerMirrorState.Display(id: D, name: "Fixture display")
func mirror(_ consent: MirrorControlConsent? = nil, scope: String? = nil, paused: Bool = false) -> ViewerMirrorState {
    .init(displays: [display], display: D, canControl: true, controlScope: scope,
          inputPaused: paused ? true : nil, pictureScope: P, controlConsent: consent)
}
check(mirror().valid, "a view-only Mirror is valid")
check(mirror(.init(phase: .offered)).valid, "offered is valid without a scope")
check(mirror(.init(phase: .pending, request: R)).valid, "pending is valid without a scope")
check(mirror(.init(phase: .granted, request: R), scope: C).valid, "granted is valid with the live scope")
check(!mirror(.init(phase: .granted, request: R)).valid, "granted without a scope is invalid")
check(!mirror(.init(phase: .pending)).valid, "pending without a request is invalid")
check(!mirror(.init(phase: .pending, request: R), scope: C).valid, "pending never carries a scope")
check(!mirror(.init(phase: .offered), scope: C).valid, "offered never carries a scope")

// MARK: The Mac's rule

let now = ContinuousClock.now

func exactAsk() -> MirrorControlPolicy.Ask {
    var ask = MirrorControlPolicy.Ask()
    ask.negotiated = true
    ask.marked = true
    ask.mode = .mirror
    ask.control = false
    ask.marker = MirrorControl.generation
    ask.requestGeneration = R
    ask.offerGeneration = R
    ask.display = D
    ask.liveDisplay = D
    ask.pictureScope = P
    ask.captureGeneration = P
    ask.displayOnline = true
    ask.displayActive = true
    ask.displayIdentified = true
    ask.displayBoundsMatch = true
    ask.unlocked = true
    ask.foreground = true
    ask.paired = true
    ask.encrypted = true
    ask.local = true
    ask.accessibility = true
    ask.captureAllowed = true
    ask.paused = false
    ask.activeMirror = true
    ask.offeredMirror = true
    ask.automaticControl = false
    ask.hasControlScope = false
    ask.hasPendingConsent = false
    ask.hasPendingWindow = false
    ask.pictureCommitted = true
    ask.spacePinned = true
    ask.promptExcluded = false
    return ask
}
check(MirrorControlPolicy.admits(exactAsk()), "the exact ask is admitted")

let askRefusals: [(String, (inout MirrorControlPolicy.Ask) -> Void, MirrorControlPolicy.Refusal)] = [
    ("not negotiated", { $0.negotiated = false }, .notNegotiated),
    ("not marked", { $0.marked = false }, .wrongMarker),
    ("another mode", { $0.mode = .windows }, .wrongMode),
    ("control true", { $0.control = true }, .controlNotFalse),
    ("no control", { $0.control = nil }, .controlNotFalse),
    ("marker 2", { $0.marker = 2 }, .wrongMarker),
    ("stale generation", { $0.requestGeneration = N }, .staleGeneration),
    ("no display", { $0.display = nil }, .noDisplay),
    ("another display", { $0.display = N }, .wrongDisplay),
    ("display offline", { $0.displayOnline = false }, .displayGone),
    ("display inactive", { $0.displayActive = false }, .displayGone),
    ("display unidentified", { $0.displayIdentified = false }, .displayChanged),
    ("display moved", { $0.displayBoundsMatch = false }, .displayChanged),
    ("locked", { $0.unlocked = false }, .notUnlocked),
    ("background", { $0.foreground = false }, .notForeground),
    ("unpaired", { $0.paired = false }, .notPaired),
    ("plaintext", { $0.encrypted = false }, .notEncrypted),
    ("away", { $0.local = false }, .notLocal),
    ("no Accessibility", { $0.accessibility = false }, .noAccessibility),
    ("no Screen Recording", { $0.captureAllowed = false }, .noCaptureAccess),
    ("paused", { $0.paused = true }, .paused),
    ("the Mac stopped control", { $0.controlStopped = true }, .controlStopped),
    ("not active", { $0.activeMirror = false }, .notActive),
    ("not offered", { $0.offeredMirror = false }, .notOffered),
    ("automatic hello", { $0.automaticControl = true }, .automaticControl),
    ("scope present", { $0.hasControlScope = true }, .scopePresent),
    ("consent pending", { $0.hasPendingConsent = true }, .consentPending),
    ("window pending", { $0.hasPendingWindow = true }, .windowPending),
    ("picture not committed", { $0.pictureCommitted = false }, .pictureNotCommitted),
    ("picture changed", { $0.pictureScope = C }, .pictureChanged),
    ("no pinned Space", { $0.spacePinned = false }, .spaceChanged),
    ("another local prompt", { $0.promptExcluded = true }, .promptShowing),
]
for (name, mutate, refusal) in askRefusals {
    var ask = exactAsk()
    mutate(&ask)
    check(MirrorControlPolicy.refusal(ask) == refusal, "ask refused: \(name) (\(MirrorControlPolicy.refusal(ask)?.rawValue ?? "admitted"))")
}

func exactGrant() -> MirrorControlPolicy.Grant {
    var grant = MirrorControlPolicy.Grant()
    grant.pendingRequest = R
    grant.request = R
    grant.consentPhase = .pending
    grant.sameSession = true
    grant.sameConnection = true
    grant.foreground = true
    grant.lockRevisionMatches = true
    grant.unlocked = true
    grant.paired = true
    grant.encrypted = true
    grant.local = true
    grant.accessibility = true
    grant.captureAllowed = true
    grant.paused = false
    grant.displayOnline = true
    grant.displayActive = true
    grant.displayIdentified = true
    grant.displayBoundsMatch = true
    grant.displayMatches = true
    grant.pictureMatches = true
    grant.epochMatches = true
    grant.publicationLive = true
    grant.noScope = true
    grant.committedPending = true
    grant.ownerCurrent = true
    grant.offeredMirror = true
    grant.spaceMatches = true
    grant.promptExcluded = false
    grant.now = now
    grant.deadline = MirrorControlPolicy.deadline(consumedAt: now)
    return grant
}
check(MirrorControlPolicy.admits(exactGrant()), "the exact grant is admitted")

let grantRefusals: [(String, (inout MirrorControlPolicy.Grant) -> Void, MirrorControlPolicy.Refusal)] = [
    ("another request", { $0.request = N }, .requestMismatch),
    ("not pending", { $0.consentPhase = .granted }, .consentPending),
    ("no consent", { $0.consentPhase = nil }, .consentPending),
    ("another session", { $0.sameSession = false }, .sessionChanged),
    ("another connection", { $0.sameConnection = false }, .connectionChanged),
    ("background", { $0.foreground = false }, .notForeground),
    ("another lock", { $0.lockRevisionMatches = false }, .lockChanged),
    ("locked", { $0.unlocked = false }, .lockChanged),
    ("unpaired", { $0.paired = false }, .notPaired),
    ("plaintext", { $0.encrypted = false }, .notEncrypted),
    ("away", { $0.local = false }, .notLocal),
    ("no Accessibility", { $0.accessibility = false }, .noAccessibility),
    ("no Screen Recording", { $0.captureAllowed = false }, .noCaptureAccess),
    ("paused", { $0.paused = true }, .paused),
    ("display offline", { $0.displayOnline = false }, .displayGone),
    ("display inactive", { $0.displayActive = false }, .displayGone),
    ("display unidentified", { $0.displayIdentified = false }, .displayChanged),
    ("display moved", { $0.displayBoundsMatch = false }, .displayChanged),
    ("another display", { $0.displayMatches = false }, .wrongDisplay),
    ("another picture", { $0.pictureMatches = false }, .pictureChanged),
    ("another epoch", { $0.epochMatches = false }, .epochChanged),
    ("publication lost", { $0.publicationLive = false }, .publicationLost),
    ("scope already present", { $0.noScope = false }, .scopePresent),
    ("pending not committed", { $0.committedPending = false }, .pendingNotCommitted),
    ("not the owner", { $0.ownerCurrent = false }, .notOwner),
    ("Mirror no longer offered", { $0.offeredMirror = false }, .notOffered),
    ("another Space", { $0.spaceMatches = false }, .spaceChanged),
    ("another local prompt", { $0.promptExcluded = true }, .promptShowing),
    ("at the deadline", { $0.now = $0.deadline }, .expired),
    ("after the deadline", { $0.now = $0.deadline + .seconds(1) }, .expired),
]
for (name, mutate, refusal) in grantRefusals {
    var grant = exactGrant()
    mutate(&grant)
    check(MirrorControlPolicy.refusal(grant) == refusal,
          "grant refused: \(name) (\(MirrorControlPolicy.refusal(grant)?.rawValue ?? "admitted"))")
}

// A Space pinned for a question or grant holds only while a current composed read names it and
// no local transition happened since: a switch away and back reads the same Space but not the
// same count.
check(MirrorControlPolicy.spaceHolds(pinned: "7", pinnedTransitions: 3, transitions: 3, fresh: "7"),
      "the pinned Space still holds")
check(!MirrorControlPolicy.spaceHolds(pinned: "7", pinnedTransitions: 3, transitions: 4, fresh: "7"),
      "a Space that came back after a transition does not hold")

// A Mirror tap acts on the app whose surface it hit. On the menu bar that is the frontmost app:
// the bar's window belongs to the window server, which owns no app a device may control.
let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
let frontApp: pid_t = 501, windowOwner: pid_t = 175
check(MirrorControlPolicy.inputOwner(at: CGPoint(x: 60, y: 10), in: screen, menuBarHeight: 33,
                                     frontmost: frontApp, frontWindow: windowOwner) == frontApp,
      "a menu bar tap is the frontmost app's, not the window server's")
check(MirrorControlPolicy.inputOwner(at: CGPoint(x: 60, y: 40), in: screen, menuBarHeight: 33,
                                     frontmost: frontApp, frontWindow: windowOwner) == windowOwner,
      "a tap below the menu bar is the front window's")
check(MirrorControlPolicy.inputOwner(at: CGPoint(x: 60, y: 10), in: screen, menuBarHeight: 0,
                                     frontmost: frontApp, frontWindow: windowOwner) == windowOwner,
      "a display with no menu bar leaves the front window's owner")
check(MirrorControlPolicy.inputOwner(at: CGPoint(x: 1600, y: 10), in: screen, menuBarHeight: 33,
                                     frontmost: frontApp, frontWindow: windowOwner) == nil,
      "a tap outside the display has no owner")

// The one deadline is monotonic and set once: a refresh or a later ask never extends the original.
let deadline = MirrorControlPolicy.deadline(consumedAt: now)
check(MirrorControlPolicy.remaining(deadline, now: now) == MirrorControlPolicy.hostWait, "the whole wait is left at the start")
check(MirrorControlPolicy.remaining(deadline, now: now + .seconds(59)) == .seconds(1), "one second left at 59")
check(MirrorControlPolicy.remaining(deadline, now: deadline) == nil, "nothing is left at the deadline")
check(MirrorControlPolicy.remaining(deadline, now: deadline + .seconds(5)) == nil, "a later instant never revives it")
check(MirrorControlPolicy.deadline(consumedAt: now + .seconds(30)) == deadline + .seconds(30),
      "a later ask gets its own deadline, while the original stays where it was")

// MARK: Stop Control at the Mac holds until Allow or a reconnect

// A Stop is the person's decision for one connection: the session keeps it across every
// republish, another connection's Allow does nothing, and only this connection's Allow clears it.
let held = HostViewerModeSession(mirrorControlConsent: true)
let heldConnection = held.identity
check(!held.mirrorControlIsStopped, "a new connection is not stopped")
held.markMirrorControlStopped()
check(held.mirrorControlIsStopped, "Stop Control marks this connection")
check(!held.allowMirrorControl(UUID()), "another connection's Allow is refused")
check(held.mirrorControlIsStopped, "another connection's Allow leaves the mark")
_ = held.offer([.mirror], at: 1, mirror: mirror(.init(phase: .granted, request: R), scope: C))
check(held.mirrorControlIsStopped, "a display or resolution change does not clear it")
held.revokeMirrorControl()
check(held.mirrorControlIsStopped, "a pause's retirement does not clear it")
check(held.allowMirrorControl(heldConnection), "this connection's Allow clears it")
check(!held.mirrorControlIsStopped, "Allow leaves control available again")
check(!held.allowMirrorControl(heldConnection), "a second Allow has nothing to clear")

// A connection's Allow is its own: another stopped connection is never touched by it.
let stoppedConnection = HostViewerModeSession(mirrorControlConsent: true)
stoppedConnection.markMirrorControlStopped()
check(!stoppedConnection.allowMirrorControl(UUID()), "another connection's Allow is refused even while stopped")
check(stoppedConnection.mirrorControlIsStopped, "and leaves the Stop")

// The person's Stop outlives one connection: it is kept by pairing identity, so a Wi-Fi drop
// and reconnect of the same device is still stopped, while another device is never affected.
var stops = MirrorControlPolicy.StopHolds()
stops.stop(kA)
check(stops.holds(kA), "Stop Control holds that device")
check(!stops.holds(kB), "another device is not affected")
stops.stop(kA)
check(stops.holds(kA), "a reconnect of the same device is still stopped")
stops.allow(kA)
check(!stops.holds(kA), "Allow Control clears it")
stops.stop(kA)
stops.pairingRemoved(kA)
check(!stops.holds(kA), "removing the pairing starts that device clean")

// A Stop survives a quit, an update and a Mac restart: saved by pairing key.
stops.stop(kA)
stops.stop(kB)
let savedStops = stops.encodedSnapshot()
var reloaded = MirrorControlPolicy.StopHolds()
check(reloaded.restore(savedStops, pairedKeys: [kA, kB]), "a saved Stop comes back after a restart")
check(reloaded.holds(kA) && reloaded.holds(kB), "both stopped devices are still stopped")
var onePairing = MirrorControlPolicy.StopHolds()
_ = onePairing.restore(savedStops, pairedKeys: [kA])
check(onePairing.holds(kA) && !onePairing.holds(kB), "a removed pairing's saved Stop is dropped")
var corrupt = MirrorControlPolicy.StopHolds()
check(corrupt.restore(Data("not json".utf8), pairedKeys: [kA, kB]), "an unreadable saved list changes the holds")
check(corrupt.holds(kA) && corrupt.holds(kB),
      "an unreadable saved list stops every paired device instead of silently allowing one")
corrupt.allow(kA)
check(!corrupt.holds(kA) && corrupt.holds(kB), "Allow Control still releases one device")
var halfReadable = MirrorControlPolicy.StopHolds()
let badEntry = try! JSONEncoder().encode(MirrorControlPolicy.StopHolds.Saved(stopped: ["not a key"]))
check(halfReadable.restore(badEntry, pairedKeys: [kA, kB]), "a saved list with an unreadable key changes the holds")
check(halfReadable.holds(kA) && halfReadable.holds(kB),
      "a saved list with an unreadable key stops every paired device")
var firstRun = MirrorControlPolicy.StopHolds()
check(!firstRun.restore(nil, pairedKeys: [kA]), "nothing saved changes nothing")
check(!firstRun.holds(kA), "a first run starts with no Stop")

// A retirement that is not a Stop never marks the connection: pause, Space, loss and prompts
// all let control come back by itself.
let retired = HostViewerModeSession(mirrorControlConsent: true)
_ = retired.offer([.mirror], at: 1, mirror: mirror())
guard let retiredSelection = retired.begin(ViewerModeRequest(generation: retired.offerGeneration,
                                                             mode: .mirror, display: D), at: 1) else {
    fatalError("the plain Mirror offer must begin")
}
_ = retired.activate(retiredSelection)
retired.retireIdleControlOffer()
check(!retired.mirrorControlIsStopped, "a Space change's retirement is not a Stop")

print("mirror-control-consent: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }
