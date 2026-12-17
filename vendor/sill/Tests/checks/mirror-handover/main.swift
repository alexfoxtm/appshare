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
            consent: Bool = true, automatic: Bool = false, stopped: Bool = false,
            askedAt: Double = 0) -> MirrorHandoverPolicy.Viewer {
    .init(connection: connection, fingerprint: key, paired: paired, encrypted: encrypted, local: local,
          mirroring: mirroring, controlConsent: consent, automaticControl: automatic,
          controlStopped: stopped, askedAt: askedAt)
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
check(MirrorHandoverPolicy.promoted([viewer(ids[2]), viewer(ids[3], stopped: true, askedAt: 99)], replacing: ids[0]) == ids[2],
      "a stopped spectator is never promoted: it would hold the slot with no control and no offer")
check(MirrorHandoverPolicy.promoted([viewer(ids[3], stopped: true, askedAt: 99)], replacing: ids[0]) == nil,
      "with only stopped waiters the slot stays empty")
check(MirrorHandoverPolicy.promoted([viewer(ids[2], askedAt: 5), viewer(ids[0], askedAt: 99)], replacing: ids[0]) == ids[2],
      "the departing owner is not a candidate")
check(MirrorHandoverPolicy.promoted([], replacing: ids[0]) == nil, "no waiting device, no promotion")
check(MirrorHandoverPolicy.promoted([viewer(ids[2], local: false)], replacing: ids[0]) == nil,
      "only ineligible waiters, no promotion")
check(MirrorHandoverPolicy.promoted([viewer(ids[2]), viewer(ids[3], stopped: true, askedAt: 99)], replacing: ids[0]) == ids[2],
      "a stopped spectator is never promoted")
check(MirrorHandoverPolicy.promoted([viewer(ids[3], stopped: true)], replacing: ids[0]) == nil,
      "only a stopped waiter leaves the slot empty")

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
    let name: String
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
    init(_ name: String, key: Data? = nil) {
        self.name = name
        self.key = key ?? Data(name.utf8)
        _ = session.offer([.mirror], at: 1, mirror: .init(displays: [.init(id: screen, name: "Screen")], display: screen,
                                                          canControl: false))
        guard let selection = session.begin(.init(generation: session.offerGeneration, mode: .mirror, display: screen), at: 1),
              session.activate(selection) else { fatalError("the Mirror must begin") }
    }
    func viewer(stopped: Bool) -> MirrorHandoverPolicy.Viewer {
        .init(connection: id, fingerprint: key, paired: true, encrypted: true, local: true,
              mirroring: session.activeMode == .mirror, controlConsent: true, automaticControl: false,
              controlStopped: stopped, askedAt: 0)
    }
    var hold: String? { listed?.mirror?.controlHold }
}
final class Mac {
    let fence = ScopedPublication()
    var devices: [Device]
    var owner: Device?
    var moves = 0
    /// The person's Stops by pairing identity, as the coordinator keeps them.
    var stopHolds = MirrorControlPolicy.StopHolds()
    init(_ devices: [Device]) {
        self.devices = devices
        owner = devices[0]
        for device in devices {
            check(fence.addIndependentMirror(device.id, display: 1, generation: device.picture, epoch: device.epoch),
                  "each device has its own running picture")
        }
        promote(devices[0])
        publish()
    }
    func stopped(_ device: Device) -> Bool {
        stopHolds.holds(device.key) || device.session.mirrorControlIsStopped
    }
    func grant(_ device: Device) -> ScopedPublication.Grant {
        .init(generation: device.picture, recipient: device.id, clipboard: false, microphone: false, mirrorDisplay: 1)
    }
    func add(_ device: Device) {
        devices.append(device)
        check(fence.addIndependentMirror(device.id, display: 1, generation: device.picture, epoch: device.epoch),
              "an added device has its own running picture")
    }
    func promote(_ device: Device) {
        check(fence.promoteIndependentMirror(device.id, grant: grant(device), epoch: device.epoch), "the new owner is promoted in place")
        owner = device
    }
    func scope(_ device: Device) -> String? { fence.mirrorInputScope(for: device.id, generation: device.picture) }
    func publish() {
        for device in devices {
            let owns = device === owner, stopped = stopped(device)
            let scope = owns ? self.scope(device) : nil
            let hold = owns ? (stopped ? MirrorControlHold.stopped : nil)
                : MirrorHandoverPolicy.hold(device.viewer(stopped: stopped), owner: owner?.id, accessibility: true)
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
            .init(viewer: device.viewer(stopped: stopped(device)), answersList: true, controlStopped: stopped(device),
                  foreground: true, unlocked: true, accessibility: true, captureAllowed: true, promptShowing: false,
                  tookAt: device.tookAt, now: now), owner: owner?.id) else {
            if answers { device.session.refusedMirrorClaim() }
            publish()
            return
        }
        device.tookAt = now
        moves += 1
        let old = owner!
        check(fence.setMirrorInput(false, generation: old.picture, epoch: old.epoch), "the old scope ends first")
        check(fence.revoke(old.picture), "the old grant ends")
        fence.removeIndependentMirror(old.id, generation: old.picture)
        promote(device)
        check(fence.addIndependentMirror(old.id, display: 1, generation: old.picture, epoch: old.epoch),
              "the device that lost control keeps its picture under the same identity")
        publish()
    }
    /// The person at the Mac presses Stop: it is kept for the device, not this socket.
    func stop(_ device: Device) {
        if device === owner, scope(device) != nil {
            check(fence.setMirrorInput(false, generation: device.picture, epoch: device.epoch), "Stop ends the scope")
        }
        stopHolds.stop(device.key)
        device.session.markMirrorControlStopped()
        publish()
    }
    func allow(_ device: Device) {
        stopHolds.allow(device.key)
        _ = device.session.allowMirrorControl(device.session.identity)
        if owner == nil { promote(device) }
        publish()
    }
    func pairingRemoved(_ device: Device) {
        stopHolds.pairingRemoved(device.key)
    }
    /// The same device comes back on a new connection: a new session and picture, the same key.
    @discardableResult
    func reconnect(_ old: Device) -> Device {
        let next = Device(old.name, key: old.key)
        if owner === old { owner = next }
        devices.removeAll { $0 === old }
        fence.removeIndependentMirror(old.id, generation: old.picture)
        add(next)
        publish()
        return next
    }
    /// The owner leaves for good: a waiting Mirror takes the slot only if the policy allows it.
    func depart() {
        guard let device = owner else { return }
        fence.removeIndependentMirror(device.id, generation: device.picture)
        devices.removeAll { $0 === device }
        owner = nil
        let waiters = devices.map { $0.viewer(stopped: stopped($0)) }
        if let successor = MirrorHandoverPolicy.promoted(waiters, replacing: device.id),
           let next = devices.first(where: { $0.id == successor }) {
            promote(next)
        }
        publish()
    }
    /// Both halves of a takeover fail; the model runs the coordinator's recovery.
    func takeoverFailed(_ claimer: Device) {
        guard let old = owner else { return }
        fence.removeIndependentMirror(old.id, generation: old.picture)
        devices.removeAll { $0 === old }
        owner = nil
        let waiters = devices.map { $0.viewer(stopped: stopped($0)) }
        if let successor = MirrorHandoverPolicy.promoted(waiters, replacing: claimer.id),
           let next = devices.first(where: { $0.id == successor }) {
            promote(next)
        }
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

// Stop Control holds the device, wherever the slot goes, and a reconnect does not undo it.
mac.stop(tablet)
check(tablet.hold == "stopped" && !tablet.granted && phone.hold == "taken", "a Stop is named to the device it stopped")
mac.touch(phone, at: 110)
check(phone.granted && !mac.stopped(phone), "a Stop on one device never moves to the other")
check(tablet.hold == "stopped", "a stopped device that only watches still says so")
mac.touch(tablet, at: 120)
check(phone.granted && mac.moves == 4, "a stopped device cannot take control")

let reconnected = mac.reconnect(tablet)
check(mac.stopped(reconnected) && reconnected.hold == "stopped", "a reconnect of the stopped device starts stopped")
let asksAfterReconnect = (phone.asks, reconnected.asks)
for _ in 0..<600 { mac.publish() }
check((phone.asks, reconnected.asks) == asksAfterReconnect, "a stopped device is never offered, so it never asks by itself")
mac.touch(reconnected, at: 121)
check(phone.granted && mac.moves == 4, "a touch on the reconnected stopped device takes nothing")
mac.pairingRemoved(reconnected)
check(!mac.stopped(reconnected), "removing the pairing starts the device clean")
mac.stop(reconnected)
mac.allow(reconnected)
check(reconnected.hold == "taken" && phone.granted, "Allow Control lets it take control again, with a touch")
mac.touch(reconnected, at: 130)
check(reconnected.granted, "and it does")

// A stopped waiter is never installed in a slot the owner left; Allow on the empty slot
// puts it back, since no touch or offer could reach it there.
let third = Device("third")
mac.add(third)
mac.stop(phone)
mac.stop(reconnected)
mac.stop(third)
mac.depart()
check(mac.owner == nil, "only stopped waiters: the slot stays empty")
check(third.hold == "stopped", "the stopped waiter still says why")
mac.allow(third)
check(mac.owner === third, "Allow Control on an empty slot puts the device back without a touch")

// Both halves of a takeover fail: an eligible waiter takes the slot, never nobody.
let fourth = Device("fourth"), fifth = Device("fifth")
mac.add(fourth)
mac.add(fifth)
mac.takeoverFailed(fourth)
check(mac.owner === fifth, "a double failure hands the slot to an eligible waiter")

// MARK: The wire

let held = ViewerMirrorState(displays: [.init(id: screen, name: "Screen")], display: screen, canControl: false, controlHold: .taken)
check(String(decoding: Wire.encode(held), as: UTF8.self).contains(#""controlHold":"taken""#), "the code is a short string")
check(Wire.decode(ViewerMirrorState.self, from: Wire.encode(held)) == held, "it round-trips")
check(!ViewerMirrorState(displays: [.init(id: screen, name: "Screen")], display: screen, canControl: true,
                         controlConsent: .init(phase: .offered), controlHold: .taken).valid, "a hold never rides beside an offer")
check(MirrorHandoverPolicy.hold(viewer(ids[1], key: keyB, consent: false, stopped: true), owner: ids[0], accessibility: true) == nil,
      "a viewer that never negotiated control is told nothing")
check(MirrorHandoverPolicy.hold(viewer(ids[1], key: keyB), owner: ids[0], accessibility: false) == nil,
      "without Accessibility no touch could be granted, so none is invited")
check(MirrorHandoverPolicy.hold(viewer(ids[1], key: keyB), owner: ids[1], accessibility: true) == nil,
      "the owner is never told another device has control")
check(MirrorHandoverPolicy.hold(viewer(ids[1], key: keyB), owner: nil, accessibility: true) == nil,
      "nobody has control, so nothing is taken")
check(MirrorHandoverPolicy.hold(viewer(ids[1], key: keyB, stopped: true), owner: ids[0], accessibility: true) == .stopped,
      "a stopped device is told control is off")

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
check(ordered(body("private func takeMirrorControl("),
              ["keepWatching(mirror, running: running)", "if viewerModeOwner == nil, mirrorCapture == nil",
               "waitingMirrorSuccessor(replacing: id)", "resetViewerMode(id)"]),
      "a double failure hands the slot on or starts the claimer over, never leaves it ownerless")
check(body("private func takeMirrorControl(").contains("mirrorControlStopped(id)"),
      "a takeover reads the device's Stop, not one connection's")
check(body("package func stopMirrorControl(").contains("mirrorStopHolds.stop(key)"),
      "Stop Control keeps the person's answer by pairing key")
check(body("package func allowMirrorControl(").contains("mirrorStopHolds.allow(key)"),
      "Allow Control clears it for that device")
check(body("private func pairingInvalidated(").contains("mirrorStopHolds.pairingRemoved(key)"),
      "removing a pairing starts that device clean")
check(body("package var mirrorStopTarget").contains("mirrorControlStopped(mirror.recipient)"),
      "the Allow Control row reads the device's Stop")
check(coordinator.contains("Self.namesControlHold ? hold : nil"),
      "one switch decides whether a hold is named to phones")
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

// MARK: A stopped device keeps only Mirror, and the Stop is saved and undoable

check(body("private func offeredViewerModes(").contains("if mirrorControlStopped(id) { return [.mirror] }"),
      "a stopped device is offered Mirror only, never App Windows or Terminal")
check(ordered(body("private func closeModesBeneathStop("),
              ["injector.stopRepeating()", "injector.releaseKeys(of: other, revoked: true)",
               "macTerminal.disconnect(other)",
               "resetViewerMode(other, note: HostViewerModeSession.viewGoneNote", "keepingConnection: true"]),
      "a stopped device's other views close, its held keys go up, and its connection stays")
check(body("private func handOverOnDeparture(").contains("mirrorCapture == nil || mirrorCapture?.recipient == id"),
      "an owner that left without a picture still hands the slot to a waiting Mirror")
check(ordered(body("package func stopMirrorControl("),
              ["mirrorStopHolds.stop(key)", "persistMirrorControlStops()", "closeModesBeneathStop(ofDevice: mirror.recipient)"]),
      "Stop is saved and closes the device's other views")
check(ordered(body("package func allowMirrorControl("),
              ["mirrorControlStopped(id)", "mirrorStopHolds.allow(key)", "persistMirrorControlStops()"]),
      "Allow rechecks that the device is still stopped, clears the Stop and saves")
check(body("package var stoppedMirrorDevices").contains("mirrorControlStopped(id)"),
      "a stopped device's row is drawn from the device's Stop, not a connection's mark")
check(body("package var stoppedMirrorDevices").contains("session.identity != shown"),
      "the device the main control row shows is not repeated")
check(body("private func takeMirrorControl(").contains("mirrorControlStopped(id)"),
      "a takeover reads the device's Stop, not one connection's")
check(ordered(body("private func takeMirrorControl("),
              ["keepWatching(mirror, running: running)", "if viewerModeOwner == nil, mirrorCapture == nil",
               "waitingMirrorSuccessor(replacing: id)", "resetViewerMode(id)"]),
      "a takeover that fails both ways hands the slot on or starts the claimer over")
check(body("package func stopMirrorControl(").contains("mirrorStopHolds.stop(key)"),
      "Stop Control keeps the answer by pairing key")
check(body("package func allowMirrorControl(").contains("mirrorStopHolds.allow(key)"),
      "Allow Control clears it for that device")
check(body("private func pairingInvalidated(").contains("mirrorStopHolds.pairingRemoved(key)"),
      "removing the pairing starts the device clean")
check(coordinator.contains("mirrorStopHolds.holds(key)"), "the stop is read by pairing key")
check(coordinator.contains("Self.namesControlHold ? hold : nil"),
      "one switch decides whether any hold is named to phones")

// MARK: Stop during a Space switch: the promoted viewer is the owner, and its request survives

check(ordered(body("private func requestViewerMode("),
              ["independentMirrors[id], request.mode == .mirror,", "viewerModeOwner != id,",
               "request.display == viewer.picture.displayUUID, request.control != nil"]),
      "a promoted viewer's Stop reaches the running-switch check, so a Stop naming the old list still wins")
check(ordered(body("package var mirrorStopTarget"),
              ["if let running = mirrorConsentSwitch, running.recipient == mirror.recipient, running.picture == mirror.generation",
               "state: .controlling(request: running.request)",
               "guard publication.mirrorInputScope"]),
      "a running switch keeps Stop Control on, before the suspended scope is read")
check(body("package var mirrorStopTarget").contains("state: .controlling(request: running.request)"),
      "a switching row is the consent request, not its dead scope")
check(ordered(body("package var mirrorStopTarget"),
              ["let request = session.mirrorControlState?.request", "state: .controlling(request: request)"]),
      "a granted row is the same request, so an item opened before the switch still matches")
check(ordered(body("private func finishMirrorConsentSwitch("),
              ["print(\"Mirror Space switch resumed control on the new desktop.\")",
               "independentMirrors[record.recipient]?.pipeline.requestKeyframe()"]),
      "a promoted viewer is asked for a frame on its own pipeline after the switch")
check(ordered(body("private func closeMirrorSpaceOverview("),
              ["guard mirrorSpaceOverviewOpened else { return }", "let attempt = mirrorSpaceOverviewAttempt",
               "guard !MirrorSpaces.overviewVisible else", "injector.chord(keyCode: 53",
               "self.mirrorSpaceOverviewAttempt == attempt", "self.mirrorSpaceOverviewOpened else { return }",
               "if MirrorSpaces.overviewVisible", "self.injector.chord(keyCode: 53"]),
      "only a Mission Control overview the switch opened is closed, after a bounded second look")
check(body("private func beginMirrorConsentSwitch(").contains("self.mirrorSpaceOverviewOpened = true"),
      "the switch remembers that it opened the overview")
check(coordinator.contains("private static let offersSpaceSwitch = false")
      && coordinator.contains("Self.offersSpaceSwitch && consent?.phase == .granted && controlScope != nil")
      && coordinator.contains("guard Self.offersSpaceSwitch, let session = viewerModes[id],"),
      "with the switch off, no marker is sent and no switch is accepted")

print("Mirror handover: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }
