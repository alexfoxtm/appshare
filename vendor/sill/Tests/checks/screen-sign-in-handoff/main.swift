// Screen sign-in handoff (ScreenSignInPolicy.Handoff, ScreenSignInFence.Unlock, ScreenSignInRelay's handoff,
// ScreenSignInHandoffHolder), compiled with StreamProtocol's sources as one module (module.txt). The pure rules, then
// the relay end to end against a fake Screen Sharing on an ephemeral 127.0.0.1 port: synthetic RFB, a synthetic
// "credential" block, a synthetic 64x48 screen, a fixture fence instead of the Mac's. No Screen Sharing, no launchd, no
// credentials, no input posted anywhere, no setting read or changed.
import Foundation
import Network

// The relay file's other callers, absent from this module.
enum ScreenSignInVerification { static func after(localPort: UInt16) -> Bool { false } }
enum SessionLock { static func consoleReading() -> LockPolicy.Reading { .offConsole } }

var failures = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) {
    if !ok { failures += 1; print("FAIL (line \(line)): \(what)") }
}
typealias F = ScreenSignIn.Frame
typealias H = ScreenSignInPolicy.Handoff
let token = UUID().uuidString.lowercased()
let other = UUID().uuidString.lowercased()
final class Box {}
let boxA = Box(), boxB = Box()
let idA = ObjectIdentifier(boxA), idB = ObjectIdentifier(boxB)
let stamp = ScreenSignInPolicy.Stamp(revision: 3, fence: 0)
extension Data {
    mutating func appendU16(_ v: UInt16) { append(UInt8(v >> 8)); append(UInt8(v & 0xff)) }
    mutating func appendU32(_ v: UInt32) { appendU16(UInt16(v >> 16)); appendU16(UInt16(v & 0xffff)) }
}

// MARK: The raw fence's unlock: verified same-user unlock apart from read loss

do {
    let f = ScreenSignInFence()
    final class N: @unchecked Sendable { var n = 0 }
    let fired = N()
    f.onChange = { _ in fired.n += 1 }
    f.look(screen: .locked, console: .thisUser)
    check(f.snapshot == .init(epoch: 0, rawLocked: true, unlock: .no), "locked, no unlock")
    f.note(.screenUnlocked)
    check(f.snapshot == .init(epoch: 1, rawLocked: false, unlock: .pending), "loginwindow's note is only pending")
    f.look(screen: .unlocked, console: .thisUser)
    check(f.snapshot == .init(epoch: 1, rawLocked: false, unlock: .own) && fired.n == 3, "a look verifies this user's unlock")
    f.note(.screenUnlocked)
    check(f.snapshot.epoch == 1 && f.snapshot.unlock == .own && fired.n == 3, "the same unlock's late note changes nothing")
    f.look(screen: .unlocked, console: .thisUser)
    check(fired.n == 3, "a same look changes nothing")
    f.look(screen: .locked, console: .thisUser)
    check(f.snapshot.rawLocked && f.snapshot.unlock == .no, "a relock ends the verified unlock")
    // Unlocked first by the look (the note late): verified, the late note ignored.
    f.look(screen: .unlocked, console: .thisUser)
    let e = f.snapshot.epoch
    check(f.snapshot.unlock == .own && e == 2, "look before note: falling from locked is a new epoch")
    f.note(.screenUnlocked)
    check(f.snapshot.epoch == e && f.snapshot.unlock == .own, "the late note keeps the epoch")
    for (screen, console) in [(LockPolicy.Screen.unreadable, LockPolicy.Console.thisUser), (.unlocked, .otherUser),
                              (.unlocked, .nobody), (.unlocked, .unreadable), (.notRead, .thisUser)] {
        f.look(screen: .unlocked, console: .thisUser)
        f.look(screen: screen, console: console)
        check(f.snapshot.unlock == .no, "read loss or another user is never an unlock (\(screen), \(console))")
    }
    f.look(screen: .locked, console: .thisUser)
    f.note(.screenUnlocked)
    f.look(screen: .locked, console: .thisUser)
    check(f.snapshot.unlock == .pending, "a locked look read before the note keeps it pending (bounded by verifyWindow)")
    f.look(screen: .unreadable, console: .thisUser)
    check(f.snapshot.unlock == .no, "read loss ends a pending unlock")
    for n in [LockPolicy.Note.screenLocked, .offConsole, .onConsole] {
        f.look(screen: .unlocked, console: .thisUser)
        let before = f.snapshot.epoch
        f.note(n)
        check(f.snapshot.unlock == .no && f.snapshot.epoch == before + 1, "\(n) ends a verified unlock with a new epoch")
    }
}

// MARK: The verdict, the lease, the hold, the controls

check(H.verdict(unlock: .own, linkReady: true) == .transfer && H.verdict(unlock: .pending, linkReady: true) == .wait
      && H.verdict(unlock: .no, linkReady: true) == .refuse && H.verdict(unlock: .own, linkReady: false) == .refuse, "verdict")
do {
    var l = H.Lease(token: token, connection: idA, heldAt: 100)
    check(!l.expired(now: 109.9) && l.expired(now: 110), "first renew within 10 s")
    var late = l
    check(!late.renew(now: 110.5) && late.renewedAt == nil, "a renew after the first deadline revives nothing")
    check(l.renew(now: 105), "renewed")
    check(!l.expired(now: 119.9) && l.expired(now: 120), "15 s absence")
    var t = 105.0
    while t < 185 { t += 5; check(l.renew(now: t), "ongoing renew at \(t)") }
    check(l.expired(now: 190), "90 s cap without a grant, however renewed")
    l.grant()
    check(!l.expired(now: 190) && !l.expired(now: t + 14.9) && l.expired(now: t + 15), "a grant lifts the cap, not the renewals")
    check(!H.gateFails(unlockedSeen: false, unlockedNow: false, heldFor: 7.9)
          && H.gateFails(unlockedSeen: false, unlockedNow: false, heldFor: 8)
          && !H.gateFails(unlockedSeen: true, unlockedNow: true, heldFor: 80)
          && H.gateFails(unlockedSeen: true, unlockedNow: false, heldFor: 9), "the gate settles within 8 s and stays unlocked")
}
do {
    let ok = H.HoldFacts(connectionCurrent: true, ready: true, paired: true, encrypted: true, ownUnlockSameEpoch: true)
    check(H.holds(ok), "held")
    let breaks: [(String, (inout H.HoldFacts) -> Void)] = [
        ("replaced socket", { $0.connectionCurrent = false }), ("not ready", { $0.ready = false }),
        ("unpaired", { $0.paired = false }), ("unencrypted", { $0.encrypted = false }), ("revoked", { $0.revoked = true }),
        ("quit", { $0.shuttingDown = true }), ("sleep", { $0.asleep = true }), ("relock", { $0.ownUnlockSameEpoch = false }),
        ("gate", { $0.gateRelocked = true }), ("other owner", { $0.otherOwnerShare = true }),
        ("share ended", { $0.grantedShareEnded = true }), ("picker ended", { $0.pickerEnded = true }),
        ("lease", { $0.leaseExpired = true }),
    ]
    for (what, change) in breaks { var f = ok; change(&f); check(!H.holds(f), "released: \(what)") }
}
do {
    let base = H.ControlFacts(paired: true, encrypted: true, ready: true, sameConnection: true,
                              holder: (token, idA), pending: nil)
    check(H.control(F(op: .renew, token: token), from: idA, base) == .renewHolder, "renew the exact holder")
    check(H.control(F(op: .release, token: token), from: idA, base) == .releaseHolder, "release the exact holder")
    check(H.control(F(op: .renew, token: other), from: idA, base) == .drop, "another token")
    check(H.control(F(op: .release, token: token), from: idB, base) == .drop, "another connection")
    check(H.control(F(op: .renew, token: token, body: Data([1])), from: idA, base) == .drop, "a body")
    check(H.control(F(op: .open, token: token), from: idA, base) == .drop, "not a control")
    for (what, change) in [("unpaired", { (f: inout H.ControlFacts) in f.paired = false }),
                           ("unencrypted", { $0.encrypted = false }), ("not ready", { $0.ready = false }),
                           ("revoked", { $0.revoked = true }), ("socket replaced", { $0.sameConnection = false })] {
        var f = base; change(&f)
        check(H.control(F(op: .renew, token: token), from: idA, f) == .drop, "dropped: \(what)")
    }
    var pending = base; pending.holder = nil; pending.pending = (token, idA)
    check(H.control(F(op: .release, token: token), from: idA, pending) == .releasePending, "release a pending [2]")
    check(H.control(F(op: .renew, token: token), from: idA, pending) == .drop, "renew never creates a holder")
    check(H.control(F(op: .release, token: other), from: idA, pending) == .drop, "never another attempt's")
    var none = base; none.holder = nil
    check(H.control(F(op: .release, token: token), from: idA, none) == .drop
          && H.control(F(op: .renew, token: token), from: idA, none) == .drop, "nothing held: nothing")
}

// MARK: The list: the handoff only beside the display offer

do {
    var list = WindowList(macName: "Mac", windows: [], active: .none)
    list.screenSignIn = token; list.screenSignInDisplay = 1; list.screenSignInHandoff = 1
    check(LockPolicy.list(list, reading: .screenLocked).screenSignInHandoff == 1, "kept beside the display offer")
    var bare = list; bare.screenSignInDisplay = nil
    check(LockPolicy.list(bare, reading: .screenLocked).screenSignInHandoff == nil, "never without the display offer")
    check(LockPolicy.list(list, reading: .unlocked).screenSignInHandoff == nil
          && LockPolicy.list(list, reading: .offConsole).screenSignInHandoff == nil, "never unlocked or off console")
}

// MARK: The channel: stops only after an acknowledged picture of a negotiated [2]

func interactiveChannel(handoff: Bool) -> ScreenSignInPolicy.Channel {
    var c = ScreenSignInPolicy.Channel(token: token, connection: idA, stamp: stamp, openedAt: 0, interactive: true, handoff: handoff)
    _ = c.ready(body: Data("synthetic".utf8))
    c.authenticated(now: 1)
    return c
}
do {
    var c = interactiveChannel(handoff: true)
    check(c.state == .interactive && !c.mayHandOff && !c.quiesce(now: 2), "no handoff before a picture was acknowledged")
    let pic = Data([0xff, 0xd8, 1, 0xff, 0xd9])
    check(c.picture(pic, now: 2).count == 1 && !c.mayHandOff, "a picture outstanding is not acknowledged")
    _ = c.fromDevice(F(op: .ack, token: token), now: 2.1)
    check(c.mayHandOff && c.quiesce(now: 3) && c.state == .handingOff, "stops after the acknowledged picture")
    check(!c.mayPicture(now: 10) && c.picture(pic, now: 10).isEmpty, "no picture while stopped")
    check(c.fromDevice(F(op: .interaction, token: token, body: Data([5, 1, 0, 0, 0, 0])), now: 3) == .frames([]),
          "a pointer that crossed is dropped")
    check(c.fromDevice(F(op: .ack, token: token), now: 3) == .frames([]) && c.state == .handingOff, "an ack is dropped")
    check(c.unlocked().isEmpty && c.state == .handingOff, "the gate's unlock does not end it")
    check(c.tick(now: 3.9).isEmpty && c.tick(now: 4) == [F.error(.closed, token: token)], "the verification window")
    var d = interactiveChannel(handoff: true)
    _ = d.picture(pic, now: 2); _ = d.fromDevice(F(op: .ack, token: token), now: 2); _ = d.quiesce(now: 3)
    check(d.handOff() == [F(op: .handoff, token: token)] && d.handedOff && d.ended && d.handOff().isEmpty, "one handoff")
    var r = interactiveChannel(handoff: true)
    _ = r.picture(pic, now: 2); _ = r.fromDevice(F(op: .ack, token: token), now: 2); _ = r.quiesce(now: 3)
    check(r.fromDevice(F(op: .release, token: token), now: 3) == .frames([]) && r.ended && !r.handedOff, "release while stopped")
    var live = interactiveChannel(handoff: true)
    check(live.fromDevice(F(op: .renew, token: token), now: 2) == .frames([]) && !live.ended, "renew before a holder: nothing")
    check(live.fromDevice(F(op: .release, token: token), now: 2) == .frames([]) && live.ended, "release is stop-only")
    var legacy = interactiveChannel(handoff: false)
    _ = legacy.picture(pic, now: 2); _ = legacy.fromDevice(F(op: .ack, token: token), now: 2)
    check(!legacy.mayHandOff && !legacy.quiesce(now: 3), "[1] never hands off")
    check(legacy.fromDevice(F(op: .release, token: token), now: 3) == .frames([F.error(.denied, token: token)]), "[1]: release refused")
    let plain = ScreenSignInPolicy.Channel(token: token, connection: idA, stamp: stamp, openedAt: 0, handoff: true)
    check(!plain.handoff, "authentication only never hands off")
}

// MARK: The relay end to end, against a fake Screen Sharing on 127.0.0.1

let v889 = Data("RFB 003.889\n".utf8), v38 = Data("RFB 003.008\n".utf8)
func ardParams() -> Data {
    var d = Data([0, 2]); d.appendU16(128)
    d.append(Data((0..<128).map { UInt8($0 & 0xff) }))
    d.append(Data((0..<128).map { UInt8(($0 * 7) & 0xff) }))
    return d
}
let credentialBlock = Data((0..<256).map { UInt8(($0 * 13) & 0xff) })   // synthetic, no credential
let fbWidth = 64, fbHeight = 48

/// A synthetic Screen Sharing: the ARD handshake, a 64x48 ServerInit, a Raw update for every request. Counts every
/// client message after the ServerInit and every byte after `mark`.
final class FakeScreenSharing: @unchecked Sendable {
    let queue = DispatchQueue(label: "fake-screen-sharing")
    let listener: NWListener
    private let lock = NSLock()
    private var conn: NWConnection?
    private var phase = 0
    private var buffer = Data()
    private var _requests = 0, _keys = 0, _pointers = 0, _sinceMark = 0, _eof = false, _marked = false
    var requests: Int { lock.lock(); defer { lock.unlock() }; return _requests }
    var keys: Int { lock.lock(); defer { lock.unlock() }; return _keys }
    var pointers: Int { lock.lock(); defer { lock.unlock() }; return _pointers }
    var sinceMark: Int { lock.lock(); defer { lock.unlock() }; return _sinceMark }
    var eof: Bool { lock.lock(); defer { lock.unlock() }; return _eof }
    var port: UInt16 { listener.port?.rawValue ?? 0 }

    init() {
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try! NWListener(using: p)
        listener.newConnectionHandler = { [self] c in
            lock.lock(); conn = c; lock.unlock()
            c.start(queue: queue)
            c.send(content: v889, completion: .idempotent)
            read(c)
        }
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 5)
    }

    func mark() { lock.lock(); _marked = true; _sinceMark = 0; lock.unlock() }

    /// An update nobody asked for (Screen Sharing's own, racing the unlock): never to reach the device.
    func pushUpdate() { queue.async { [self] in if let c = currentConn() { c.send(content: update(), completion: .idempotent) } } }

    /// Apple ends the session (as it does at a disconnect; macOS then locks).
    func drop() { queue.async { [self] in currentConn()?.cancel() } }

    private func currentConn() -> NWConnection? { lock.lock(); defer { lock.unlock() }; return conn }

    private func update() -> Data {
        var d = Data([0, 0]); d.appendU16(1)
        d.appendU16(0); d.appendU16(0); d.appendU16(UInt16(fbWidth)); d.appendU16(UInt16(fbHeight)); d.appendU32(0)
        d.append(Data(repeating: 0x7f, count: fbWidth * fbHeight * 4))
        return d
    }

    private func read(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [self] data, _, done, error in
            if let data, !data.isEmpty {
                lock.lock(); if _marked { _sinceMark += data.count }; lock.unlock()
                buffer.append(data)
                parse(c)
            }
            if done || error != nil { lock.lock(); _eof = true; lock.unlock(); return }
            read(c)
        }
    }

    private func take(_ n: Int) -> Data? {
        guard buffer.count >= n else { return nil }
        let d = buffer.prefix(n); buffer.removeFirst(n); return Data(d)
    }

    private func parse(_ c: NWConnection) {
        while true {
            switch phase {
            case 0: guard take(12) != nil else { return }; c.send(content: Data([3, 1, 2, 30]), completion: .idempotent); phase = 1
            case 1: guard take(1) != nil else { return }; c.send(content: ardParams(), completion: .idempotent); phase = 2
            case 2: guard take(256) != nil else { return }; c.send(content: Data([0, 0, 0, 0]), completion: .idempotent); phase = 3
            case 3:
                guard take(1) != nil else { return }
                var d = Data(); d.appendU16(UInt16(fbWidth)); d.appendU16(UInt16(fbHeight))
                d.append(Data([32, 24, 0, 1, 0, 255, 0, 255, 0, 255, 16, 8, 0, 0, 0, 0])); d.appendU32(4); d.append(Data("fake".utf8))
                c.send(content: d, completion: .idempotent); phase = 4
            default:
                guard let type = buffer.first else { return }
                switch type {
                case 0: guard take(20) != nil else { return }
                case 2:
                    guard buffer.count >= 4 else { return }
                    let n = Int(buffer[buffer.startIndex + 2]) << 8 | Int(buffer[buffer.startIndex + 3])
                    guard take(4 + 4 * n) != nil else { return }
                case 3:
                    guard take(10) != nil else { return }
                    lock.lock(); _requests += 1; lock.unlock()
                    c.send(content: update(), completion: .idempotent)
                case 4: guard take(8) != nil else { return }; lock.lock(); _keys += 1; lock.unlock()
                case 5: guard take(6) != nil else { return }; lock.lock(); _pointers += 1; lock.unlock()
                default: buffer.removeAll(); return
                }
            }
        }
    }
}

/// The paired device's side, as a fixture: answers the handshake, acknowledges each `data` and picture, records all.
final class Harness: @unchecked Sendable {
    let fence = ScreenSignInFence()
    let server = FakeScreenSharing()
    var relay: ScreenSignInRelay!
    private let lock = NSLock()
    private var _frames: [F] = []
    private var _ended: [ScreenSignIn.Reason?] = []
    private var _holder: ScreenSignInHandoffHolder?
    private var _gone = false
    private var step = 0
    var autoAck = true
    var frames: [F] { lock.lock(); defer { lock.unlock() }; return _frames }
    var ended: [ScreenSignIn.Reason?] { lock.lock(); defer { lock.unlock() }; return _ended }
    var holder: ScreenSignInHandoffHolder? { lock.lock(); defer { lock.unlock() }; return _holder }
    var gone: Bool { lock.lock(); defer { lock.unlock() }; return _gone }

    init(handoff: Bool) {
        fence.look(screen: .locked, console: .thisUser)
        let fence = fence
        let epoch = fence.snapshot.epoch
        relay = ScreenSignInRelay(
            token: token, connectionID: idA, stamp: .init(revision: 3, fence: epoch), includesAccount: true,
            interactive: true, handoff: handoff,
            writeBlockedBy: { let f = fence.snapshot; return f.rawLocked && f.epoch == epoch ? nil : .rawLockFence },
            handoffVerdict: { let f = fence.snapshot; return (H.verdict(unlock: f.unlock, linkReady: true), f.epoch) },
            handedOff: { [self] h in lock.lock(); _holder = h; lock.unlock() },
            handoffGone: { [self] in lock.lock(); _gone = true; lock.unlock() },
            deliver: { [self] f, live in
                // The server's egress fence: only `close`, `error` and `handoff` regardless of liveness.
                guard f.op == .close || f.op == .error || f.op == .handoff || live() else { return }
                device(f)
            },
            ended: { [self] r, _ in lock.lock(); _ended.append(r); lock.unlock() })
        relay.proveBefore = { true }
        relay.proveAfter = { _ in true }
        relay.consoleAccount = { "synthetic" }
        relay.displayRevisionNow = { 1 }
        relay.mainRegion = { w, h in ScreenSignInScreen.Region(x: 0, y: 0, width: w, height: h) }
        relay.serverPort = server.port
        relay.start()
    }

    private func device(_ f: F) {
        lock.lock(); _frames.append(f); let ack = autoAck; lock.unlock()
        switch f.op {
        case .data:
            relay.device(F(op: .ack, token: token))
            lock.lock(); let s = step; step += 1; lock.unlock()
            switch s {
            case 0: relay.device(F(op: .data, token: token, body: v38))
            case 1: relay.device(F(op: .data, token: token, body: Data([30])))
            case 2: relay.device(F(op: .data, token: token, body: credentialBlock))
            default: break
            }
        case .picture where ack: relay.device(F(op: .ack, token: token))
        default: break
        }
    }

    func send(_ f: F) { relay.device(f) }
    func pictures() -> Int { frames.filter { $0.op == .picture }.count }
}

func waitUntil(_ seconds: Double, _ cond: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end { if cond() { return true }; usleep(10_000) }
    return cond()
}
func settle(_ seconds: Double = 0.4) { usleep(UInt32(seconds * 1_000_000)) }
let key = Data([4, 1, 0, 0, 0, 0, 0, 0x61]), pointer = Data([5, 1, 0x80, 0, 0x80, 0])

/// Up to the device's first acknowledged picture and one key through, the way a person types at Apple's lock screen.
func interactive(handoff: Bool, _ name: String) -> Harness {
    let h = Harness(handoff: handoff)
    check(waitUntil(10) { h.pictures() >= 1 }, "\(name): a picture of the synthetic lock screen")
    settle(0.3)
    h.send(F(op: .interaction, token: token, body: key))
    check(waitUntil(3) { h.server.keys == 1 }, "\(name): a key reaches the authenticated socket before the unlock")
    return h
}

/// After `mark`: nothing more to Screen Sharing, and nothing but `allowed` to the device, for a while.
func silent(_ h: Harness, since: Int, allowed: [ScreenSignIn.Op], _ name: String) {
    h.server.pushUpdate()
    h.send(F(op: .interaction, token: token, body: key))
    h.send(F(op: .interaction, token: token, body: pointer))
    settle(0.5)
    check(h.server.sinceMark == 0, "\(name): no byte (request, key, pointer) to Screen Sharing after the fence (\(h.server.sinceMark))")
    let later = h.frames.dropFirst(since).map(\.op)
    check(later.allSatisfy { allowed.contains($0) }, "\(name): only \(allowed) to the device after the fence, got \(later)")
}

do {   // The relay's callback first: stops at the note, holds the socket at the verifying look.
    let h = interactive(handoff: true, "callback first")
    h.server.mark()
    let before = h.frames.count
    h.fence.note(.screenUnlocked)
    h.relay.rawChanged()
    check(waitUntil(1) { h.relay.handingOff }, "callback first: stopped at the raw unlock note")
    silent(h, since: before, allowed: [], "callback first, pending")
    check(h.holder == nil && h.ended.isEmpty, "callback first: nothing handed off before the look")
    h.fence.look(screen: .unlocked, console: .thisUser)
    h.relay.rawChanged()
    check(waitUntil(1) { h.holder != nil }, "callback first: held after the verifying look")
    check(h.frames.dropFirst(before).map(\.op) == [.handoff], "callback first: one handoff, nothing else")
    check(h.ended.count == 1 && h.ended.first! == nil, "callback first: the attempt ended without a reason")
    silent(h, since: before + 1, allowed: [], "callback first, held")
    check(!h.server.eof && h.holder?.held == true, "callback first: Apple's session is still open")
    check(h.holder?.identity.token == token && h.holder?.identity.connectionID == idA && h.holder?.identity.fenceEpoch == 1,
          "callback first: the holder's identity")
    // Apple ends it, then macOS locks: the fence no longer reads the verified unlock at the held epoch.
    h.server.drop()
    h.fence.note(.screenLocked)
    let s = h.fence.snapshot
    let facts = H.HoldFacts(connectionCurrent: true, ready: true, paired: true, encrypted: true,
                            ownUnlockSameEpoch: s.unlock == .own && s.epoch == h.holder!.identity.fenceEpoch)
    check(!H.holds(facts), "Apple's disconnect, then the lock: released")
    h.holder?.release()
    check(h.holder?.held == false, "released")
    h.holder?.release()   // idempotent
}

do {   // The fence seen first by the relay itself (a pump, a tick, a write or a picture being encoded): no callback.
    let h = interactive(handoff: true, "fence first")
    h.server.mark()
    let before = h.frames.count
    h.fence.note(.screenUnlocked)
    h.server.pushUpdate()
    check(waitUntil(1) { h.relay.handingOff }, "fence first: the relay stopped by itself")
    h.fence.look(screen: .unlocked, console: .thisUser)
    check(waitUntil(1.5) { h.holder != nil }, "fence first: held at the next tick's judgement")
    check(h.frames.dropFirst(before).map(\.op) == [.handoff], "fence first: one handoff, no picture")
    silent(h, since: before + 1, allowed: [], "fence first, held")
    h.holder?.release()
    check(waitUntil(2) { h.server.eof }, "release closes Apple's session")
}

do {   // Read loss after the note: never an unlock; closed.
    let h = interactive(handoff: true, "read loss")
    h.server.mark()
    h.fence.note(.screenUnlocked)
    h.relay.rawChanged()
    h.fence.look(screen: .unreadable, console: .thisUser)
    h.relay.rawChanged()
    check(waitUntil(2) { h.server.eof } && h.holder == nil, "read loss: the socket closed, nothing held")
    check(h.frames.last == F.error(.closed, token: token) && h.ended.first! == .closed, "read loss: error closed")
    check(h.server.sinceMark == 0, "read loss: nothing written after the fence")
}

do {   // No verifying look within the window: closed.
    let h = interactive(handoff: true, "no look")
    h.fence.note(.screenUnlocked)
    h.relay.rawChanged()
    check(waitUntil(3) { h.server.eof } && h.holder == nil && h.ended.first! == .closed, "no look: closed after the window")
}

do {   // The device's release while stopped: closed silently.
    let h = interactive(handoff: true, "release pending")
    let before = h.frames.count
    h.fence.note(.screenUnlocked)
    h.relay.rawChanged()
    check(waitUntil(1) { h.relay.handingOff }, "release pending: stopped")
    h.send(F(op: .release, token: token))
    h.fence.look(screen: .unlocked, console: .thisUser)
    h.relay.rawChanged()
    check(waitUntil(2) { h.server.eof } && h.holder == nil, "release pending: the socket closed, nothing held")
    check(h.frames.count == before, "release pending: nothing to the device")
}

do {   // Not negotiated ([1]): the raw unlock cancels the socket at once, as before.
    let h = interactive(handoff: false, "legacy")
    h.fence.note(.screenUnlocked)
    h.relay.rawChanged()
    h.fence.look(screen: .unlocked, console: .thisUser)
    check(waitUntil(2) { h.server.eof } && h.holder == nil && !h.relay.handingOff, "legacy: closed, never held")
}

do {   // [2] whose picture was never acknowledged: closed, never held.
    let h = Harness(handoff: true)
    h.autoAck = false
    check(waitUntil(10) { h.pictures() >= 1 }, "unacknowledged: a picture went")
    h.fence.note(.screenUnlocked)
    h.relay.rawChanged()
    h.fence.look(screen: .unlocked, console: .thisUser)
    h.relay.rawChanged()
    check(waitUntil(2) { h.server.eof } && h.holder == nil, "unacknowledged picture: closed, never held")
}

do {   // Screen Sharing ends the session (FIN) between the stop and the verifying look: never handed off.
    let h = interactive(handoff: true, "FIN while stopped")
    let before = h.frames.count
    h.fence.note(.screenUnlocked)
    h.relay.rawChanged()
    check(waitUntil(1) { h.relay.handingOff }, "FIN while stopped: stopped")
    h.server.drop()
    settle(0.3)
    h.fence.look(screen: .unlocked, console: .thisUser)
    h.relay.rawChanged()
    settle(0.5)
    check(h.holder == nil && h.ended.first! == .closed, "FIN while stopped: closed, a half-closed socket never held")
    check(!h.frames.dropFirst(before).contains { $0.op == .handoff }, "FIN while stopped: no handoff")
}

do {   // Screen Sharing ends the session after it was held: the holder hears it from the last, unopened read.
    let h = interactive(handoff: true, "EOF when held")
    h.fence.note(.screenUnlocked)
    h.relay.rawChanged()
    h.fence.look(screen: .unlocked, console: .thisUser)
    h.relay.rawChanged()
    check(waitUntil(1.5) { h.holder != nil }, "EOF when held: held")
    h.server.drop()
    check(waitUntil(2) { h.gone } && h.holder?.held == false, "EOF when held: the holder ends and says so")
}

if failures > 0 { print("screen-sign-in-handoff: \(failures) failed"); exit(1) }
print("screen-sign-in-handoff: every check passed")
