import Foundation

// Inert check of the Mirror slot handover: who replaces an owner that is still
// present, which Stop Control hold carries, and which waiting device moves up.
// No socket, display, session or person.

var passed = 0
var failed = 0
func check(_ condition: @autoclosure () -> Bool, _ label: String) {
    if condition() { passed += 1 } else { failed += 1; print("FAIL \(label)") }
}

// Identities and pairing keys stay distinct and alive for the whole check.
let objects = (0..<8).map { _ in NSObject() }
let ids = objects.map(ObjectIdentifier.init)
let keyA = Data("device-A".utf8)
let keyB = Data("device-B".utf8)

func viewer(_ connection: ObjectIdentifier, key: Data? = keyA, paired: Bool = true,
            encrypted: Bool = true, local: Bool = true, mirroring: Bool = true,
            consent: Bool = true, automatic: Bool = false, askedAt: Double = 0) -> MirrorHandoverPolicy.Viewer {
    .init(connection: connection, fingerprint: key, paired: paired, encrypted: encrypted, local: local,
          mirroring: mirroring, controlConsent: consent, automaticControl: automatic, askedAt: askedAt)
}

// MARK: The same paired device's newer connection replaces the older owner

check(MirrorHandoverPolicy.replacesOwner(viewer(ids[1]), owner: viewer(ids[0])),
      "the same pairing key on a newer connection replaces")
check(!MirrorHandoverPolicy.replacesOwner(viewer(ids[1], key: keyB), owner: viewer(ids[0])),
      "another device never replaces")
check(!MirrorHandoverPolicy.replacesOwner(viewer(ids[1], key: nil), owner: viewer(ids[0], key: nil)),
      "an unpaired connection never replaces, even keyless against keyless")
check(!MirrorHandoverPolicy.replacesOwner(viewer(ids[0]), owner: viewer(ids[0])),
      "a connection never replaces itself")
check(!MirrorHandoverPolicy.replacesOwner(viewer(ids[1]), owner: viewer(ids[0], mirroring: false)),
      "an owner that is not mirroring is not replaced")
check(!MirrorHandoverPolicy.replacesOwner(viewer(ids[1], mirroring: false), owner: viewer(ids[0])),
      "a newcomer that is not mirroring does not replace")
check(!MirrorHandoverPolicy.replacesOwner(viewer(ids[1], paired: false), owner: viewer(ids[0])),
      "an unpaired newcomer does not replace")
check(!MirrorHandoverPolicy.replacesOwner(viewer(ids[1]), owner: viewer(ids[0], paired: false)),
      "an unpaired owner is not replaced")

// MARK: Stop Control

check(MirrorHandoverPolicy.carriesStopControl(.sameDeviceReplacement),
      "a same-device replacement carries the person's Stop")
check(!MirrorHandoverPolicy.carriesStopControl(.ownerDeparted),
      "a departing owner's Stop never follows the slot to a survivor")

// MARK: Who moves up when the owner leaves

let waiters = [viewer(ids[2], askedAt: 10), viewer(ids[3], askedAt: 30), viewer(ids[4], askedAt: 20)]
check(MirrorHandoverPolicy.promoted(waiters, replacing: ids[0]) == ids[3],
      "the waiting device that asked most recently wins")
check(MirrorHandoverPolicy.promoted([viewer(ids[2]), viewer(ids[3], paired: false, askedAt: 99)], replacing: ids[0]) == ids[2],
      "an unpaired spectator is never promoted")
check(MirrorHandoverPolicy.promoted([viewer(ids[2]), viewer(ids[3], encrypted: false, askedAt: 99)], replacing: ids[0]) == ids[2],
      "a plaintext spectator is never promoted")
check(MirrorHandoverPolicy.promoted([viewer(ids[2]), viewer(ids[3], local: false, askedAt: 99)], replacing: ids[0]) == ids[2],
      "an away spectator is never promoted")
check(MirrorHandoverPolicy.promoted([viewer(ids[2]), viewer(ids[3], consent: false, askedAt: 99)], replacing: ids[0]) == ids[2],
      "a spectator that never negotiated consent is never promoted")
check(MirrorHandoverPolicy.promoted([viewer(ids[2]), viewer(ids[3], automatic: true, askedAt: 99)], replacing: ids[0]) == ids[2],
      "an automatic-control spectator is never promoted")
check(MirrorHandoverPolicy.promoted([viewer(ids[2]), viewer(ids[3], mirroring: false, askedAt: 99)], replacing: ids[0]) == ids[2],
      "a spectator with no running capture is never promoted")
check(MirrorHandoverPolicy.promoted([viewer(ids[2], askedAt: 5), viewer(ids[0], askedAt: 99)], replacing: ids[0]) == ids[2],
      "the departing owner is not a candidate")
check(MirrorHandoverPolicy.promoted([], replacing: ids[0]) == nil, "no waiting device, no promotion")
check(MirrorHandoverPolicy.promoted([viewer(ids[2], local: false)], replacing: ids[0]) == nil,
      "only ineligible waiters, no promotion")

// MARK: The device touched last takes control
//
// Two live devices against the real session, publication and policy. The Mac model keeps only what
// the coordinator keeps: the owner, the running captures and when each device last took control.

func claim(_ change: (inout MirrorHandoverPolicy.Claim) -> Void = { _ in }) -> MirrorHandoverPolicy.Claim {
    var claim = MirrorHandoverPolicy.Claim(viewer: viewer(ids[1], key: keyB), answersList: true, controlStopped: false,
                                           foreground: true, unlocked: true, accessibility: true, captureAllowed: true,
                                           promptShowing: false, tookAt: nil, now: 100)
    change(&claim)
    return claim
}
check(MirrorHandoverPolicy.takes(claim(), owner: ids[0]), "a touch on a watching paired device takes control")
check(!MirrorHandoverPolicy.takes(claim(), owner: nil), "a free slot is offered, never claimed")
check(!MirrorHandoverPolicy.takes(claim(), owner: ids[1]), "the owner has nothing to claim")
let refusals: [(String, (inout MirrorHandoverPolicy.Claim) -> Void)] = [
    ("an old list", { $0.answersList = false }),
    ("a stopped connection", { $0.controlStopped = true }),
    ("a device in the background", { $0.foreground = false }),
    ("a locked Mac", { $0.unlocked = false }),
    ("no Accessibility", { $0.accessibility = false }),
    ("no capture access", { $0.captureAllowed = false }),
    ("an open Mac prompt", { $0.promptShowing = true }),
    ("a second takeover within a second", { $0.tookAt = 99.1 }),
    ("an unpaired viewer", { $0.viewer = viewer(ids[1], key: keyB, paired: false) }),
    ("a viewer with no pairing key", { $0.viewer = viewer(ids[1], key: nil) }),
    ("a plaintext viewer", { $0.viewer = viewer(ids[1], key: keyB, encrypted: false) }),
    ("an away viewer", { $0.viewer = viewer(ids[1], key: keyB, local: false) }),
    ("a viewer with no picture", { $0.viewer = viewer(ids[1], key: keyB, mirroring: false) }),
    ("a viewer that never negotiated control", { $0.viewer = viewer(ids[1], key: keyB, consent: false) }),
]
for (label, change) in refusals {
    check(!MirrorHandoverPolicy.takes(claim(change), owner: ids[0]), "\(label) takes nothing")
}
check(MirrorHandoverPolicy.takes(claim { $0.tookAt = 99 }, owner: ids[0]), "a second later it may take control again")

let screen = "4d5e6f70-8192-4dae-bfc0-3b4c5d6e7f80"
final class Device {
    let object = NSObject()
    var id: ObjectIdentifier { ObjectIdentifier(object) }
    let key: Data
    let session = HostViewerModeSession(mirrorControlConsent: true)
    let picture = UUID()
    var epoch = UUID()
    var tookAt: Double?
    var listed: ViewerModeState?
    var granted = false
    var asks = 0
    init(_ name: String) {
        key = Data(name.utf8)
        _ = session.offer([.mirror], at: 1, mirror: .init(displays: [.init(id: screen, name: "Screen")], display: screen,
                                                          canControl: false))
        guard let selection = session.begin(.init(generation: session.offerGeneration, mode: .mirror, display: screen), at: 1),
              session.activate(selection) else { fatalError("the Mirror must begin") }
    }
    var viewer: MirrorHandoverPolicy.Viewer {
        .init(connection: id, fingerprint: key, paired: true, encrypted: true, local: true,
              mirroring: session.activeMode == .mirror, controlConsent: true, automaticControl: false, askedAt: 0)
    }
    var hold: String? { listed?.mirror?.controlHold }
}
final class Mac {
    let fence = ScopedPublication()
    let devices: [Device]
    var owner: Device
    var moves = 0
    init(_ devices: [Device]) {
        self.devices = devices
        owner = devices[0]
        for device in devices {
            check(fence.addIndependentMirror(device.id, display: 1, generation: device.picture, epoch: device.epoch),
                  "each device has its own running picture")
        }
        promote(owner)
        publish()
    }
    func grant(_ device: Device) -> ScopedPublication.Grant {
        .init(generation: device.picture, recipient: device.id, clipboard: false, microphone: false, mirrorDisplay: 1)
    }
    func promote(_ device: Device) {
        check(fence.promoteIndependentMirror(device.id, grant: grant(device), epoch: device.epoch), "the new owner is promoted in place")
        owner = device
    }
    func scope(_ device: Device) -> String? { fence.mirrorInputScope(for: device.id, generation: device.picture) }
    func publish() {
        for device in devices {
            let owns = device === owner, stopped = device.session.mirrorControlIsStopped
            let scope = owns ? self.scope(device) : nil
            let hold = owns ? (stopped ? MirrorControlHold.stopped : nil)
                : MirrorHandoverPolicy.hold(device.viewer, owner: owner.id, controlStopped: stopped, accessibility: true)
            // A live grant is shown as "no offer": the model needs no second question object.
            let consent: MirrorControlConsent? = owns && !stopped && scope == nil ? .init(phase: .offered) : nil
            let state = ViewerMirrorState(displays: [.init(id: screen, name: "Screen")], display: screen, canControl: owns && !stopped,
                                          pictureScope: device.picture.uuidString.lowercased(), controlConsent: consent,
                                          controlHold: hold)
            check(state.valid, "every list is valid")
            let last = device.listed
            device.listed = device.session.offer([.mirror], at: 1, mirror: state)
            device.granted = scope != nil
            if device.listed != last, consent != nil { phoneAsks(device) }
        }
    }
    /// Every phone, old or new, asks by itself on an offer and on nothing else.
    func phoneAsks(_ device: Device) {
        device.asks += 1
        guard device === owner else { return }
        check(fence.setMirrorInput(true, generation: device.picture, epoch: device.epoch), "the owner's ask is granted")
        publish()
    }
    func touch(_ device: Device, generation: String? = nil, at now: Double) {
        guard device.hold == "taken" else { return }
        let answers = (generation ?? device.session.offerGeneration) == device.session.offerGeneration
        guard answers, MirrorHandoverPolicy.takes(
            .init(viewer: device.viewer, answersList: true, controlStopped: device.session.mirrorControlIsStopped,
                  foreground: true, unlocked: true, accessibility: true, captureAllowed: true, promptShowing: false,
                  tookAt: device.tookAt, now: now), owner: owner.id) else {
            if answers { device.session.refusedMirrorClaim() }
            publish()
            return
        }
        device.tookAt = now
        moves += 1
        let old = owner
        check(fence.setMirrorInput(false, generation: old.picture, epoch: old.epoch), "the old scope ends first")
        check(fence.revoke(old.picture), "the old grant ends")
        fence.removeIndependentMirror(old.id, generation: old.picture)
        promote(device)
        check(fence.addIndependentMirror(old.id, display: 1, generation: old.picture, epoch: old.epoch),
              "the device that lost control keeps its picture under the same identity")
        publish()
    }
}

let phone = Device("phone"), tablet = Device("tablet")
let mac = Mac([phone, tablet])
check(phone.granted && !tablet.granted && tablet.hold == "taken", "the first device controls and the second is told why it does not")
let phoneScope = mac.scope(phone)
let before = (phone.asks, tablet.asks)
for _ in 0..<600 { mac.publish() }   // 60 s of republished lists
check(mac.moves == 0 && (phone.asks, tablet.asks) == before && phone.granted, "two idle devices never exchange control")

mac.touch(tablet, at: 100)
check(tablet.granted && !phone.granted && mac.moves == 1, "the device touched last controls the Mac")
check(phone.hold == "taken" && tablet.hold == nil, "the other device is told, and the new one is not")
check(phone.listed?.mirror?.pictureScope == phone.picture.uuidString.lowercased(), "losing control keeps the same picture")
check(mac.fence.allows(.frame, to: phone.id, generation: phone.picture), "its frames still pass")
check(mac.scope(phone) == nil && mac.scope(tablet) != phoneScope, "late input under the old scope is refused")
check(!mac.fence.allows(.scopedFieldFocus, to: phone.id, generation: phone.picture), "the old device gets no input-adjacent kind")
let after = (phone.asks, tablet.asks)
for _ in 0..<600 { mac.publish() }
check(mac.moves == 1 && (phone.asks, tablet.asks) == after, "the device that lost control never takes it back by itself")

mac.touch(phone, at: 100.2)
check(phone.granted, "its own touch takes control back at once")
let spent = tablet.session.offerGeneration
mac.touch(tablet, at: 100.6)
check(phone.granted && mac.moves == 2, "one device takes control at most once a second")
check(tablet.session.offerGeneration != spent && tablet.hold == "taken", "a refused claim gets a new list it can answer")
mac.touch(tablet, generation: spent, at: 101.5)
check(phone.granted, "a claim under an old list takes nothing")
mac.touch(tablet, at: 101.5)
check(tablet.granted && mac.moves == 3, "the next touch works")

// Stop Control holds one connection, wherever the slot goes.
tablet.session.markMirrorControlStopped()
check(mac.fence.setMirrorInput(false, generation: tablet.picture, epoch: tablet.epoch), "Stop ends the scope")
mac.publish()
check(tablet.hold == "stopped" && !tablet.granted && phone.hold == "taken", "a Stop is named to the device it stopped")
mac.touch(phone, at: 110)
check(phone.granted && !phone.session.mirrorControlIsStopped, "a Stop on one device never moves to the other")
check(tablet.hold == "stopped", "a stopped device that only watches still says so")
mac.touch(tablet, at: 120)
check(phone.granted && mac.moves == 4, "a stopped device cannot take control")
check(tablet.session.allowMirrorControl(tablet.session.identity), "Allow Control at the Mac")
mac.publish()
check(tablet.hold == "taken" && phone.granted, "Allow Control lets it take control again, with a touch")
mac.touch(tablet, at: 130)
check(tablet.granted, "and it does")

// MARK: The wire

let held = ViewerMirrorState(displays: [.init(id: screen, name: "Screen")], display: screen, canControl: false, controlHold: .taken)
check(String(decoding: Wire.encode(held), as: UTF8.self).contains(#""controlHold":"taken""#), "the code is a short string")
check(Wire.decode(ViewerMirrorState.self, from: Wire.encode(held)) == held, "it round-trips")
check(!ViewerMirrorState(displays: [.init(id: screen, name: "Screen")], display: screen, canControl: true,
                         controlConsent: .init(phase: .offered), controlHold: .taken).valid, "a hold never rides beside an offer")
check(MirrorHandoverPolicy.hold(viewer(ids[1], key: keyB, consent: false), owner: ids[0], controlStopped: true, accessibility: true) == nil,
      "a viewer that never negotiated control is told nothing")
check(MirrorHandoverPolicy.hold(viewer(ids[1], key: keyB), owner: ids[0], controlStopped: false, accessibility: false) == nil,
      "without Accessibility no touch could be granted, so none is invited")
check(MirrorHandoverPolicy.hold(viewer(ids[1], key: keyB), owner: ids[1], controlStopped: false, accessibility: true) == nil,
      "the owner is never told another device has control")
check(MirrorHandoverPolicy.hold(viewer(ids[1], key: keyB), owner: nil, controlStopped: false, accessibility: true) == nil,
      "nobody has control, so nothing is taken")

// MARK: The coordinator's order, read as text: no check can hold a real key down

let arguments = CommandLine.arguments
let coordinatorPath = arguments.firstIndex(of: "--coordinator-mutant").flatMap {
    arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil
} ?? "Sources/SillHost/StreamCoordinator.swift"
let coordinator = (try? String(contentsOfFile: coordinatorPath, encoding: .utf8)) ?? ""
func body(_ start: String) -> String {
    guard let from = coordinator.range(of: start),
          let to = coordinator.range(of: "\n    }\n", range: from.upperBound..<coordinator.endIndex) else { return "" }
    return String(coordinator[from.upperBound..<to.lowerBound])
}
func ordered(_ text: String, _ parts: [String]) -> Bool {
    var from = text.startIndex
    for part in parts {
        guard let hit = text.range(of: part, range: from..<text.endIndex) else { return false }
        from = hit.upperBound
    }
    return true
}
check(ordered(body("private func takeMirrorControl("),
              ["MirrorHandoverPolicy.takes(", "session.refusedMirrorClaim()", "return", "mirrorTookAt[key] = now",
               "moveMirrorOwnership(from: owner, to: id)", "promoteMirror(id)", "keepWatching(mirror, running: running)"]),
      "a takeover is judged, then ends the old authority, then promotes, then keeps the old picture")
check(ordered(body("package func moveMirrorOwnership("), ["retireMirrorControl(capture: mirror)", "viewerModeOwner = nil",
                                                          "stopMirror(for: previous)", "viewerModeOwner = next"]),
      "the old control is retired before the slot moves")
check(ordered(body("private func retireMirrorControl("),
              ["publication.setMirrorInput(false", "injector.stopRepeating()",
               "injector.releaseKeys(of: mirror.recipient, revoked: true)"]),
      "the scope goes first, then repeating and held keys and the open drag")
check(ordered(body("private func requestViewerMode("),
              ["request.mirrorControlConsent != nil, viewerModeOwner != id,", "takeMirrorControl(", "askMirrorControl("]),
      "a watching device's marked ask is a claim, never an ordinary ask")
check(!body("private func takeMirrorControl(").contains("carryMirrorControlStopped"), "a takeover carries no Stop")

print("Mirror handover: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }
