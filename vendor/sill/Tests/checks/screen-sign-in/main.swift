// Screen sign-in (ScreenSignIn, ScreenSignInRFB, ScreenSignInPolicy, ScreenSignInService), pure, compiled with
// StreamProtocol's sources as one module (module.txt). Fake RFB peers only: no Screen Sharing, no credentials, no
// launchd, no port. Every byte "encrypted" here is a synthetic pattern.
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) {
    if !ok { failures += 1; print("FAIL (line \(line)): \(what)") }
}
let token = UUID().uuidString.lowercased()
let other = UUID().uuidString.lowercased()
typealias F = ScreenSignIn.Frame
extension Data {
    mutating func appendU16(_ v: UInt16) { append(UInt8(v >> 8)); append(UInt8(v & 0xff)) }
    mutating func appendU32(_ v: UInt32) { appendU16(UInt16(v >> 16)); appendU16(UInt16(v & 0xffff)) }
}

// MARK: The frame codec

for op in ScreenSignIn.Op.allCases {
    let body: Data
    switch op {
    case .data: body = Data([1, 2, 3])
    case .error: body = Data("busy".utf8)
    case .picture: body = Data([0xff, 0xd8, 0xff, 0xd9])
    case .interaction: body = Data([5, 1, 0xff, 0xff, 0, 0])
    default: body = Data()
    }
    let f = F(op: op, token: token, body: body)
    let enc = f.encoded()
    check(enc.count == 1 + 36 + body.count && enc[0] == op.rawValue, "layout \(op)")
    check(F.decode(enc) == f, "round trip \(op)")
}
check(ScreenSignIn.Op.open.rawValue == 1 && ScreenSignIn.Op.ready.rawValue == 2 && ScreenSignIn.Op.data.rawValue == 3
      && ScreenSignIn.Op.close.rawValue == 4 && ScreenSignIn.Op.error.rawValue == 5 && ScreenSignIn.Op.ack.rawValue == 6, "op numbers frozen")
check(ScreenSignIn.Reason.allCases.map(\.rawValue) == ["unavailable", "busy", "timeout", "denied", "closed", "locked"], "reasons frozen")
check(StreamMessageKind.screenSignIn.rawValue == 206, "kind 206")
check(ScreenSignIn.maxDevicePayloadBytes == 1 + 36 + 65_536 && ScreenSignIn.maxPayloadBytes == 37 + 262_144
      && ScreenSignIn.displayGeneration == 1 && ScreenSignIn.generation == 1, "limits")
check(!ScreenSignIn.Op.open.fromHost && !ScreenSignIn.Op.ready.fromDevice && !ScreenSignIn.Op.error.fromDevice
      && ScreenSignIn.Op.data.fromHost && ScreenSignIn.Op.ack.fromDevice, "directions")
check(F.decode(F(op: .open, token: token.uppercased()).encoded()) == nil, "uppercase token refused")
check(F.decode(F(op: .open, token: String(token.dropLast()) + "z").encoded()) == nil, "non-hex token refused")
check(F.decode(Data([1]) + Data(token.utf8.dropLast())) == nil, "short refused")
check(F.decode(Data([0]) + Data(token.utf8)) == nil && F.decode(Data([12]) + Data(token.utf8)) == nil, "unknown op refused")
let handoffOpen = F(op: .open, token: token, body: Data([2]))
check(handoffOpen.handoffOpen && handoffOpen.interactiveOpen && F.decode(handoffOpen.encoded()) == handoffOpen
      && !F(op: .open, token: token, body: Data([1])).handoffOpen, "socket handoff requires its own explicit open")
check(ScreenSignIn.Op.handoff.fromHost && !ScreenSignIn.Op.handoff.fromDevice &&
      ScreenSignIn.Op.renew.fromDevice && !ScreenSignIn.Op.renew.fromHost &&
      ScreenSignIn.Op.release.fromDevice && !ScreenSignIn.Op.release.fromHost &&
      !F(op: .renew, token: token, body: Data([1])).bodyIsValid, "handoff controls have fixed direction and no payload")
check(F.decode(F(op: .open, token: token, body: Data([1])).encoded())?.interactiveOpen == true
      && !F(op: .open, token: token).interactiveOpen && !ScreenSignIn.Op.picture.fromDevice
      && !ScreenSignIn.Op.interaction.fromHost, "interactive display needs a distinct open and directional messages")
check(!ScreenSignIn.validInteraction(Data([5, 2, 0, 0, 0, 0])) &&
      !ScreenSignIn.validInteraction(Data([4, 1, 0, 0, 1, 0, 0xd8, 0])), "disallowed pointer mask and surrogate key refused")
check(F.decode(F(op: .open, token: token, body: Data([0])).encoded()) == nil, "open with a body refused")
check(F.decode(F(op: .ack, token: token, body: Data([0])).encoded()) == nil, "ack with a body refused")
check(F.decode(F(op: .data, token: token).encoded()) == nil, "empty data refused")
check(F.decode(F(op: .data, token: token, body: Data(count: 65_536)).encoded()) != nil, "65536 data taken")
check(F.decode(F(op: .data, token: token, body: Data(count: 65_537)).encoded()) == nil, "65537 data refused")
check(F.decode(F(op: .error, token: token, body: Data("nope".utf8)).encoded()) == nil, "unknown reason refused")
check(F.decode(F.error(.locked, token: token).encoded())?.reason == .locked, "locked reason")
check(ScreenSignIn.isToken(token) && !ScreenSignIn.isToken("{\(token.dropFirst(2))}") && !ScreenSignIn.isToken(""), "isToken")

// MARK: Hello and the list

do {
    var hello = Hello(); hello.screenSignIn = 1
    let json = String(decoding: try JSONEncoder().encode(hello), as: UTF8.self)
    check(json.contains("\"screenSignIn\":1") && !json.contains("screenSignInAccount"), "legacy hello")
    hello.screenSignInAccount = ScreenSignIn.accountGeneration
    hello.screenSignInFeedback = ScreenSignIn.feedbackGeneration
    let extendedHello = try JSONEncoder().encode(hello)
    let decodedHello = try JSONDecoder().decode(Hello.self, from: extendedHello)
    check(String(decoding: extendedHello, as: UTF8.self).contains("\"screenSignInAccount\":1")
          && String(decoding: extendedHello, as: UTF8.self).contains("\"screenSignInFeedback\":1")
          && decodedHello == hello, "account and feedback hello keys round trip")
    let thinHello = try JSONDecoder().decode(Hello.self, from: Data("{}".utf8))
    check(thinHello.screenSignIn == nil && thinHello.screenSignInAccount == nil && thinHello.screenSignInFeedback == nil, "thin hello")
    var list = WindowList(macName: "Mac", windows: [], active: .none)
    list.screenSignIn = token
    check(LockPolicy.list(list, reading: .screenLocked).screenSignIn == token, "offer kept on this user's locked screen")
    check(LockPolicy.list(list, reading: .offConsole).screenSignIn == nil, "never off console")
    check(LockPolicy.list(list, reading: .offConsole, offConsoleView: true).screenSignIn == nil, "never in the off-console view")
    check(LockPolicy.list(list, reading: .unlocked).screenSignIn == nil, "never unlocked")
    let locked = LockPolicy.list(list, reading: .screenLocked)
    let lj = String(decoding: try JSONEncoder().encode(locked), as: UTF8.self)
    check(lj.contains("\"screenSignIn\":\"\(token)\"") && lj.contains("\"locked\":true"), "list key")
    list.screenSignInStatus = "limit"
    check(LockPolicy.list(list, reading: .screenLocked).screenSignInStatus == nil, "an offer excludes a status")
    list.screenSignIn = nil
    let limited = LockPolicy.list(list, reading: .screenLocked)
    let decodedList = try JSONDecoder().decode(WindowList.self, from: JSONEncoder().encode(limited))
    check(decodedList.screenSignInStatus == "limit" && decodedList.screenSignIn == nil, "locked status round trip")
    check(LockPolicy.list(list, reading: .unlocked).screenSignInStatus == nil &&
          LockPolicy.list(list, reading: .offConsole, offConsoleView: true).screenSignInStatus == nil,
          "a status is removed outside this user's screen lock")
    var plain = WindowList(macName: "Mac", windows: [], active: .none)
    plain.screenSignIn = nil
    check(!String(decoding: try JSONEncoder().encode(LockPolicy.list(plain, reading: .unlocked)), as: UTF8.self).contains("screenSignIn"),
          "unlocked list byte for byte without it")
} catch { check(false, "json \(error)") }

// MARK: The RFB filter, with a fake Screen Sharing and a fake device

let v889 = Data("RFB 003.889\n".utf8), v38 = Data("RFB 003.008\n".utf8)
func ardParams(keyLength: Int = 128) -> Data {
    var d = Data([0, 2]); d.appendU16(UInt16(keyLength))
    d.append(Data((0..<keyLength).map { UInt8($0 & 0xff) }))            // a synthetic "prime"
    d.append(Data((0..<keyLength).map { UInt8(($0 * 7) & 0xff) }))      // a synthetic public key
    return d
}
let credentialBlock = Data((0..<(128 + 128)).map { UInt8(($0 * 13) & 0xff) })   // synthetic ciphertext, no credential
func serverInit(name: String = "Synthetic") -> Data {
    var d = Data(); d.appendU16(1440); d.appendU16(900)
    d.append(Data([32, 24, 0, 1, 0, 255, 0, 255, 0, 255, 16, 8, 0, 0, 0, 0]))
    d.appendU32(UInt32(name.utf8.count)); d.append(Data(name.utf8))
    return d
}

/// Runs a scripted exchange; returns what each side received and how it ended.
struct Run { var toDevice = Data(); var toServer = Data(); var fail: ScreenSignIn.Reason?; var rfb = ScreenSignInRFB() }
func run(_ steps: [(fromServer: Bool, bytes: Data)], chunk: Int = .max) -> Run {
    var r = Run()
    for s in steps {
        var i = 0
        while i < s.bytes.count, r.fail == nil {
            let piece = s.bytes.subdata(in: i..<min(s.bytes.count, i + chunk))
            i += piece.count
            let out = s.fromServer ? r.rfb.fromServer(piece) : r.rfb.fromDevice(piece)
            if s.fromServer { r.toDevice.append(out.toPeer) } else { r.toServer.append(out.toPeer) }
            if let f = out.fail { r.fail = f }
        }
        if s.bytes.isEmpty, r.fail == nil {}
    }
    return r
}
let happy: [(fromServer: Bool, bytes: Data)] = [
    (true, v889), (false, v38), (true, Data([3, 1, 2, 30])), (false, Data([30])),
    (true, ardParams()), (false, credentialBlock), (true, Data([0, 0, 0, 0])),
]
for chunk in [Int.max, 1, 5] {
    var r = run(happy, chunk: chunk)
    check(r.fail == nil && r.rfb.authenticated && !r.rfb.attached, "happy path (chunk \(chunk))")
    let expectDevice = v38 + Data([1, 30]) + ardParams() + Data([0, 0, 0, 0])
    check(r.toDevice == expectDevice, "device sees 3.8, [30] alone, the params and the result (chunk \(chunk))")
    check(r.toServer == v38 + Data([30]) + credentialBlock, "server sees 3.8, 30 and the block unchanged (chunk \(chunk))")
    // The device's ClientInit after the result: dropped, never passed.
    let ci = r.rfb.fromDevice(Data([0]))
    check(ci.toPeer.isEmpty && ci.fail == nil, "device ClientInit dropped")
    // The host's own: one shared byte, once.
    check(r.rfb.hostClientInit() == Data([1]) && r.rfb.hostClientInit() == nil, "host ClientInit [1] once")
    var seen = Data()
    for b in serverInit() { let o = r.rfb.fromServer(Data([b])); seen.append(o.toPeer); check(o.fail == nil, "server init byte") }
    check(seen.isEmpty && r.rfb.attached, "ServerInit consumed, never passed")
    let after = r.rfb.fromServer(Data([0, 0, 0, 1, 0, 0, 0, 0]))
    check(after.toPeer.isEmpty && after.fail == nil && r.rfb.discardedAfterInit == 8, "anything after it discarded")
    check(r.rfb.fromDevice(Data([3, 0, 0, 0, 0, 0, 5, 160, 3, 132])).toPeer.isEmpty, "no framebuffer request passes")
    check(r.rfb.fromDevice(Data([4, 1, 0, 0, 0, 0, 0, 0x61])).toPeer.isEmpty, "no key passes")
    check(r.rfb.fromDevice(Data([6, 0, 0, 0, 0, 0, 0, 1, 0x61])).toPeer.isEmpty, "no clipboard passes")
}
do {   // The 3.8 server version is taken too.
    var steps = happy; steps[0] = (true, v38)
    check(run(steps).rfb.authenticated, "RFB 003.008 server")
}
func ends(_ steps: [(fromServer: Bool, bytes: Data)], _ reason: ScreenSignIn.Reason, _ what: String, line: Int = #line) {
    let r = run(steps)
    check(r.fail == reason && !r.rfb.authenticated, what, line: line)
    var rfb = r.rfb
    check(rfb.fromServer(Data([0])).toPeer.isEmpty && rfb.fromDevice(Data([0])).toPeer.isEmpty, "nothing after the end: \(what)", line: line)
}
ends([(true, Data("RFB 003.007\n".utf8))], .unavailable, "old server version")
ends([(true, Data("RFB 004.001\n".utf8))], .unavailable, "unknown server version")
ends([(true, v889), (false, v889)], .denied, "device must say 3.8")
ends([(true, v889), (false, Data("RFB 003.003\n".utf8))], .denied, "device 3.3")
ends([(true, v889), (false, v38), (true, Data([2, 1, 2]))], .unavailable, "no type 30: None and VNC never shown")
ends([(true, v889), (false, v38), (true, Data([0, 0, 0, 0, 4]) + Data("nope".utf8))], .unavailable, "server refused at once")
do {
    let r = run([(true, v889), (false, v38), (true, Data([3, 1, 2, 30]))])
    check(r.toDevice.suffix(2) == Data([1, 30]), "list cut to 30 alone")
}
ends([(true, v889), (false, v38), (true, Data([2, 1, 30])), (false, Data([1]))], .denied, "device picked None")
ends([(true, v889), (false, v38), (true, Data([2, 1, 30])), (false, Data([2]))], .denied, "device picked VNC")
ends([(true, v889), (false, v38), (true, Data([1, 30])), (false, Data([30])), (true, ardParams(keyLength: 32))], .unavailable, "short key")
ends([(true, v889), (false, v38), (true, Data([1, 30])), (false, Data([30])), (true, Data([0, 2, 4, 1]))], .unavailable, "long key")
do {   // A refusal: the result and its reason reach the device, then it ends. One try.
    var steps = happy; steps[6] = (true, Data([0, 0, 0, 1, 0, 0, 0, 6]) + Data("failed".utf8))
    let r = run(steps)
    check(r.fail == .denied && !r.rfb.authenticated, "refused account")
    check(r.toDevice.suffix(14) == Data([0, 0, 0, 1, 0, 0, 0, 6]) + Data("failed".utf8), "refusal passed on")
    var rfb = r.rfb
    check(rfb.fromDevice(Data("RFB 003.008\n".utf8)).toPeer.isEmpty, "no second attempt on it")
}
do {
    var steps = happy; steps[6] = (true, Data([0, 0, 0, 1, 0, 0, 8, 0]))
    check(run(steps).fail == .denied, "a reason past its bound")
}
do {   // Screen Sharing speaking before the host's ClientInit.
    var steps = happy; steps[6] = (true, Data([0, 0, 0, 0, 0]))
    check(run(steps).fail == .unavailable, "bytes after the result before ClientInit")
}
do {   // A ServerInit whose name is past its bound.
    var r = run(happy)
    _ = r.rfb.hostClientInit()
    var bad = serverInit(); bad.replaceSubrange(20..<24, with: Data([0, 0, 8, 1]))
    check(r.rfb.fromServer(bad).fail == .unavailable, "name bound")
}
do {   // Floods ahead of their turn.
    check(run([(false, Data(count: 5000))]).fail == .denied, "device flood")
    check(run([(true, v889), (true, Data(count: 5000))]).fail == .denied, "server flood")
}

// MARK: Who is offered it

let yes = ScreenSignInPolicy.Facts(hello: true, paired: true, encrypted: true, ready: true, revoked: false, shuttingDown: false,
                                   established: true, reading: .screenLocked, rawStillLocked: true)
check(ScreenSignInPolicy.offers(yes), "offered")
for (path, what) in [(\ScreenSignInPolicy.Facts.hello, "hello"), (\.paired, "paired"), (\.encrypted, "encrypted"),
                     (\.ready, "ready"), (\.established, "established"), (\.rawStillLocked, "raw lock")] as [(WritableKeyPath<ScreenSignInPolicy.Facts, Bool>, String)] {
    var f = yes; f[keyPath: path] = false
    check(!ScreenSignInPolicy.offers(f), "needs \(what)")
}
for (path, what) in [(\ScreenSignInPolicy.Facts.revoked, "revoked"), (\.shuttingDown, "stopping")] as [(WritableKeyPath<ScreenSignInPolicy.Facts, Bool>, String)] {
    var f = yes; f[keyPath: path] = true
    check(!ScreenSignInPolicy.offers(f), "not \(what)")
}
for r in [LockPolicy.Reading.unlocked, .offConsole] { var f = yes; f.reading = r; check(!ScreenSignInPolicy.offers(f), "not at \(r)") }

// MARK: The token

final class Box { let id = 0 }
let a = ObjectIdentifier(Box()), aBox = Box(), bBox = Box()
let idA = ObjectIdentifier(aBox), idB = ObjectIdentifier(bBox)
_ = a
var made = 0
func mk() -> String { made += 1; return UUID().uuidString.lowercased() }
let s1 = ScreenSignInPolicy.Stamp(revision: 4, fence: 9)
var offers = ScreenSignInPolicy.Offers()
let t1 = offers.token(for: idA, eligible: true, stamp: s1, now: 0, make: mk)!
check(offers.token(for: idA, eligible: true, stamp: s1, now: 1, make: mk) == t1 && made == 1, "stable for one stamp")
let t2 = offers.token(for: idA, eligible: true, stamp: .init(revision: 4, fence: 10), now: 1, make: mk)!
check(t2 != t1, "a raw note changes it")
check(offers.consume(t1, for: idA, stamp: .init(revision: 4, fence: 10), now: 2) == .closed, "an old token refused")
let s2 = ScreenSignInPolicy.Stamp(revision: 4, fence: 10)
let tb = offers.token(for: idB, eligible: true, stamp: s2, now: 1, make: mk)!
let cBox = Box(), idC = ObjectIdentifier(cBox)
let unused = offers.token(for: idC, eligible: true, stamp: s2, now: 1, make: mk)!
check(offers.consume(tb, for: idA, stamp: s2, now: 2) == .closed, "another connection's token refused")
check(offers.consume(t2, for: idA, stamp: .init(revision: 5, fence: 10), now: 2) == .closed, "another revision refused")
check(offers.consume(t2, for: idA, stamp: s2, now: 2) == nil && offers.inFlight == t2, "consumed")
check(offers.consume(t2, for: idA, stamp: s2, now: 2) == .closed, "never twice")
check(offers.publication(for: idA, eligible: true, feedback: true, stamp: s2, now: 2) == (t2, nil),
      "listed while its attempt lasts")
check(offers.publication(for: idB, eligible: true, feedback: true, stamp: s2, now: 2) == (nil, "busy"),
      "a second viewer can see busy even with a previously published token")
check(offers.publication(for: idB, eligible: true, feedback: false, stamp: s2, now: 2) == (tb, nil),
      "a legacy viewer's list is unchanged")
check(offers.consume(tb, for: idB, stamp: s2, now: 2) == .busy, "one at a time")
check(offers.token(for: idB, eligible: true, stamp: s2, now: 2, make: mk) == nil, "no fresh token while one is under way")
offers.ended(t2, now: 10)
check(offers.consume(unused, for: idC, stamp: s2, now: 11) == .closed, "a pre-issued offer on another socket cannot skip the cooldown")
check(offers.current[idA] == nil, "retired at its end")
check(offers.publication(for: idA, eligible: true, feedback: true, stamp: s2, now: 11) == (nil, "cooldown"), "cool-down")
let recovered = ScreenSignInPolicy.Stamp(revision: s2.revision, fence: s2.fence + 1)
check(offers.publication(for: idA, eligible: false, feedback: true, stamp: recovered, now: 11.5) == (nil, nil),
      "no status while the raw witness is missing")
check(offers.publication(for: idA, eligible: true, feedback: true, stamp: recovered, now: 11.6) == (nil, "cooldown"),
      "raw lock recovery does not skip the cooldown")
let t3 = offers.token(for: idA, eligible: true, stamp: recovered, now: 12, make: mk)
offers.revokeStale(stamp: recovered)
check(t3 != nil && t3 != t2 && offers.current[idA]?.token == t3, "rotation and same-stamp republication after the cooldown")
check(offers.token(for: idA, eligible: false, stamp: recovered, now: 12, make: mk) == nil && offers.current[idA] == nil, "ineligible: dropped")
var capped = ScreenSignInPolicy.Offers()
var now = 0.0
for i in 0..<ScreenSignInPolicy.attemptsPerLock {
    let t = capped.token(for: idA, eligible: true, stamp: s1, now: now)!
    check(capped.consume(t, for: idA, stamp: s1, now: now) == nil, "attempt \(i)")
    now += 5; capped.ended(t, now: now); now += 5
}
check(capped.publication(for: idA, eligible: true, feedback: true, stamp: s1, now: now) == (nil, "limit"), "attempt cap per lock")
check(capped.publication(for: idA, eligible: false, feedback: true, stamp: s1, now: now) == (nil, nil),
      "feedback goes away with eligibility")
check(capped.publication(for: idA, eligible: true, feedback: false, stamp: s1, now: now) == (nil, nil),
      "feedback requires negotiation")
check(capped.token(for: idA, eligible: true, stamp: .init(revision: 5, fence: 1), now: now) != nil, "a new lock starts over")

// MARK: One channel

var ch = ScreenSignInPolicy.Channel(token: token, connection: idA, stamp: s1, openedAt: 100)
check(ch.toDevice(Data([1]), now: 100).isEmpty, "nothing before ready")
check(ch.ready() == [F(op: .ready, token: token)] && ch.ready().isEmpty, "ready once")
var accountChannel = ScreenSignInPolicy.Channel(token: token, connection: idA, stamp: s1, openedAt: 100)
let shortName = String(repeating: "é", count: 31) + "a"
let ready = accountChannel.ready(body: Data(shortName.utf8))
check(ready.count == 1 && ready.first.flatMap { F.decode($0.encoded()) }?.accountName == shortName
      && F(op: .ready, token: token).accountName == nil, "a 63-byte UTF-8 account round trips and legacy ready has none")
let invalidAccountBodies: [Data?] = [nil, Data([0xff]), Data([0]), Data("short\u{0085}name".utf8), Data(repeating: 0x61, count: 64)]
for body in invalidAccountBodies {
    if let body {
        check(F.decode(F(op: .ready, token: token, body: body).encoded()) == nil, "malformed account rejected by codec")
    }
    var unavailable = ScreenSignInPolicy.Channel(token: token, connection: idA, stamp: s1, openedAt: 100)
    check(unavailable.ready(body: body) == [F.error(.unavailable, token: token)] && unavailable.ended,
          "unavailable or malformed account ends the channel without a ready")
}
check(ch.toDevice(Data([1, 2]), now: 101) == [F(op: .data, token: token, body: Data([1, 2]))], "first data")
check(ch.toDevice(Data([3]), now: 101).isEmpty && ch.queue == [3], "second waits for the ack")
check(ch.fromDevice(F(op: .ack, token: token), now: 102) == .frames([F(op: .data, token: token, body: Data([3]))]), "ack sends the next")
check(ch.fromDevice(F(op: .data, token: token, body: Data([9])), now: 102) == .write(Data([9])), "device data written")
check(ch.deviceDataWritten() == [F(op: .ack, token: token)] && ch.deviceDataWritten().isEmpty, "acked once, after the write")
_ = ch.fromDevice(F(op: .data, token: token, body: Data([9])), now: 103)
check(ch.fromDevice(F(op: .data, token: token, body: Data([9])), now: 103) == .frames([F.error(.denied, token: token)]), "second unacked data: denied")
check(ch.ended && ch.toDevice(Data([1]), now: 104).isEmpty && ch.deviceDataWritten().isEmpty, "nothing after the end, no queued ack")
check(ch.fromDevice(F(op: .ack, token: token), now: 104) == .frames([]) && ch.end(.closed).isEmpty, "ended once")

var big = ScreenSignInPolicy.Channel(token: token, connection: idA, stamp: s1, openedAt: 0)
_ = big.ready()
let frames = big.toDevice(Data(count: ScreenSignInPolicy.maxQueued), now: 0)
check(frames.count == 1 && frames[0].body.count == ScreenSignInPolicy.maxQueued, "a whole queue in one data")
check(big.toDevice(Data(count: ScreenSignInPolicy.maxQueued), now: 0).isEmpty, "waits for the ack")
check(big.toDevice(Data(count: 1), now: 0) == [F.error(.denied, token: token)], "bounded queue")

var spurious = ScreenSignInPolicy.Channel(token: token, connection: idA, stamp: s1, openedAt: 0)
_ = spurious.ready()
check(spurious.fromDevice(F(op: .ack, token: token), now: 0) == .frames([F.error(.denied, token: token)]), "ack with nothing outstanding")
var wrongOp = ScreenSignInPolicy.Channel(token: token, connection: idA, stamp: s1, openedAt: 0)
check(wrongOp.fromDevice(F(op: .open, token: token), now: 0) == .frames([F.error(.denied, token: token)]), "a second open")
var closedByDevice = ScreenSignInPolicy.Channel(token: token, connection: idA, stamp: s1, openedAt: 0)
check(closedByDevice.fromDevice(F(op: .close, token: token), now: 0) == .frames([]) && closedByDevice.ended, "device close: silent")

var t = ScreenSignInPolicy.Channel(token: token, connection: idA, stamp: s1, openedAt: 0)
check(t.tick(now: 7.9).isEmpty && t.tick(now: 8) == [F.error(.timeout, token: token)], "open timeout")
t = ScreenSignInPolicy.Channel(token: token, connection: idA, stamp: s1, openedAt: 0); _ = t.ready()
_ = t.toDevice(Data([1]), now: 1)
check(t.tick(now: 15.9).isEmpty && t.tick(now: 16) == [F.error(.timeout, token: token)], "ack timeout")
t = ScreenSignInPolicy.Channel(token: token, connection: idA, stamp: s1, openedAt: 0); _ = t.ready()
check(t.tick(now: 119).isEmpty && t.tick(now: 120) == [F.error(.timeout, token: token)], "handshake timeout")

// Authenticated: waiting for macOS, never an unlock by itself.
var w = ScreenSignInPolicy.Channel(token: token, connection: idA, stamp: s1, openedAt: 0); _ = w.ready()
w.authenticated(now: 50)
check(w.state == .waitingForUnlock, "waiting")
check(w.fromDevice(F(op: .data, token: token, body: Data([1])), now: 51) == .frames([F(op: .ack, token: token)]), "device ClientInit acked and dropped")
check(w.tick(now: 59.9).isEmpty, "still waiting")
check(w.tick(now: 60) == [F.error(.locked, token: token)], "still locked: locked")
w = ScreenSignInPolicy.Channel(token: token, connection: idA, stamp: s1, openedAt: 0); _ = w.ready(); w.authenticated(now: 50)
check(w.unlocked() == [F(op: .close, token: token)], "macOS unlocked: close")
var notYet = ScreenSignInPolicy.Channel(token: token, connection: idA, stamp: s1, openedAt: 0); _ = notYet.ready()
check(notYet.unlocked() == [F.error(.closed, token: token)], "an unlock before any authentication: closed, never success")

// MARK: The whole attempt, channel and filter together, as the relay composes them

do {
    var c = ScreenSignInPolicy.Channel(token: token, connection: idA, stamp: s1, openedAt: 0)
    var rfb = ScreenSignInRFB()
    var toDevice: [F] = []
    var toServer = Data()
    var clock = 0.0
    func serverSays(_ d: Data) {
        let o = rfb.fromServer(d)
        toDevice += c.toDevice(o.toPeer, now: clock)
        if rfb.authenticated, c.state == .relaying {
            c.authenticated(now: clock)
            if let i = rfb.hostClientInit() { toServer.append(i) }
        }
    }
    func deviceSays(_ d: Data) {
        if case .write(let b) = c.fromDevice(F(op: .data, token: token, body: d), now: clock) {
            toServer.append(rfb.fromDevice(b).toPeer); toDevice += c.deviceDataWritten()
        }
    }
    func deviceAcks() { if case .frames(let f) = c.fromDevice(F(op: .ack, token: token), now: clock) { toDevice += f } }
    toDevice += c.ready()
    serverSays(v889); deviceAcks(); deviceSays(v38)
    serverSays(Data([3, 1, 2, 30])); deviceAcks(); deviceSays(Data([30]))
    serverSays(ardParams()); deviceAcks(); deviceSays(credentialBlock)
    serverSays(Data([0, 0, 0, 0])); deviceAcks()
    deviceSays(Data([1]))                                // the device's ClientInit
    serverSays(serverInit())
    let bodies = toDevice.filter { $0.op == .data }.map(\.body).reduce(Data(), +)
    check(bodies == v38 + Data([1, 30]) + ardParams() + Data([0, 0, 0, 0]), "the device got the handshake and the result, nothing more")
    check(toServer == v38 + Data([30]) + credentialBlock + Data([1]), "Screen Sharing got the handshake and the host's one ClientInit")
    check(rfb.attached && c.state == .waitingForUnlock, "attached, waiting")
    clock = 1000
    check(c.tick(now: clock) == [F.error(.locked, token: token)], "no unlock: locked")
}

// MARK: launchd's job as launchctl prints it

let printed = """
system/com.apple.screensharing = {
\tactive count = 1
\tpath = /System/Library/LaunchDaemons/com.apple.screensharing.plist
\ttype = LaunchDaemon
\tstate = running

\tprogram = /System/Library/CoreServices/RemoteManagement/screensharingd.bundle/Contents/MacOS/screensharingd
\tpid = 4242
\tdomain = system
\tsockets = {
\t\t"Listener" = {
\t\t\ttype = stream
\t\t\tservice name = vnc-server

\t\t\tsockets = {
\t\t\t\t19 (no bytes to read)
\t\t\t\t20 (no bytes to read)
\t\t\t}

\t\t\tpassive = 1
\t\t}
\t}
}
"""
let job = ScreenSignInService.parse(printed)!
check(ScreenSignInService.trusted(job) && ScreenSignInService.runningTrusted(job) && job.pid == 4242, "the job")
check(!ScreenSignInService.runningTrusted(ScreenSignInService.parse(printed.replacingOccurrences(of: "state = running", with: "state = not running"))!), "not running")
check(!ScreenSignInService.runningTrusted(ScreenSignInService.parse(printed.replacingOccurrences(of: "\tpid = 4242\n", with: ""))!), "no pid")
check(ScreenSignInService.trusted(ScreenSignInService.parse(printed.replacingOccurrences(of: "\tpid = 4242\n", with: ""))!), "idle job, listener held")
for (from, to, what) in [("/System/Library/LaunchDaemons/com.apple.screensharing.plist", "/Library/LaunchDaemons/x.plist", "plist"),
                         ("screensharingd.bundle/Contents/MacOS/screensharingd\n", "screensharingd.bundle/Contents/MacOS/evil\n", "program"),
                         ("domain = system", "domain = user/501", "domain"),
                         ("service name = vnc-server", "service name = other", "service"),
                         ("\t\t\t\t19 (no bytes to read)\n\t\t\t\t20 (no bytes to read)\n", "", "no sockets held")] {
    let j = ScreenSignInService.parse(printed.replacingOccurrences(of: from, with: to))
    check(j.map { !ScreenSignInService.trusted($0) } ?? true, "untrusted: \(what)")
}
check(ScreenSignInService.parse("system/com.apple.other = {\n}") == nil, "another job")
check(ScreenSignInService.parse("") == nil, "nothing printed")

// MARK: The kernel's socket table (a synthetic one, in netstat -anv -p tcp's layout)

let head = "Active Internet connections (including servers)\nProto Recv-Q Send-Q  Local Address          Foreign Address        (state)          rxbytes      txbytes  rhiwat  shiwat          process:pid    state  options           gencnt    flags   flags1 usecnt rtncnt fltrs\n"
func row(_ proto: String, _ local: String, _ foreign: String, _ state: String, _ owner: String) -> String {
    "\(proto)       0      0  \(local)  \(foreign)  \(state)  0  0  131072  131072  \(owner)  00180 00000006 0000000000000028 00000000 00000800 1 0 000000\n"
}
let listeners = row("tcp4", "*.5900", "*.*", "LISTEN", "launchd:1") + row("tcp6", "*.5900", "*.*", "LISTEN", "launchd:1")
let ourRow = row("tcp4", "127.0.0.1.5900", "127.0.0.1.52852", "ESTABLISHED", "screensharingd:43727")
let theirs = row("tcp4", "127.0.0.1.52852", "127.0.0.1.5900", "ESTABLISHED", "SillHost:777")
check(ScreenSignInService.peer(head + listeners + theirs + ourRow, localPort: 52852, jobPid: 43727) == .init(name: "screensharingd", pid: 43727), "the peer")
check(ScreenSignInService.peer(head + listeners + theirs + ourRow, localPort: 52853, jobPid: 43727) == nil, "another port")
check(ScreenSignInService.peer(head + listeners + ourRow + ourRow, localPort: 52852, jobPid: 43727) == nil, "two rows")
check(ScreenSignInService.peer(head + row("tcp4", "127.0.0.1.5900", "*.*", "LISTEN", "evil:900") + listeners + ourRow, localPort: 52852, jobPid: 43727) == nil,
      "another listener on 5900")
check(ScreenSignInService.peer(head + listeners + ourRow.replacingOccurrences(of: "screensharingd:43727", with: "evil:43727"), localPort: 52852, jobPid: 43727)?.name == "evil",
      "the owner's name is reported as is (the caller requires screensharingd)")
check(ScreenSignInService.peer(head + listeners + ourRow.replacingOccurrences(of: "ESTABLISHED", with: "CLOSE_WAIT"), localPort: 52852, jobPid: 43727) == nil, "not established")
check(ScreenSignInService.peer(listeners + ourRow, localPort: 52852, jobPid: 43727) == nil, "no header")
check(ScreenSignInService.peer(head.replacingOccurrences(of: "process:pid", with: "pid") + listeners + ourRow, localPort: 52852, jobPid: 43727) == nil, "no owner column")
check(ScreenSignInService.peer(head + listeners + ourRow.replacingOccurrences(of: "screensharingd:43727", with: "screen sharing:43727"), localPort: 52852, jobPid: 43727) == nil,
      "a row that does not split into the columns")

let inherited = row("tcp4", "*.5900", "*.*", "LISTEN", "launchd:1") + row("tcp6", "*.5900", "*.*", "LISTEN", "screensharingd:43727")
check(ScreenSignInService.peer(head + inherited + ourRow, localPort: 52852, jobPid: 43727) == .init(name: "screensharingd", pid: 43727),
      "the job's own process holds an inherited listener")
check(ScreenSignInService.peer(head + inherited + ourRow, localPort: 52852, jobPid: 5) == nil, "a listener of another screensharingd pid")
check(ScreenSignInService.peer(head + row("tcp6", "*.5900", "*.*", "LISTEN", "evil:43727") + ourRow, localPort: 52852, jobPid: 43727) == nil,
      "the job's pid under another name")

// MARK: The raw fence

let fence = ScreenSignInFence()
final class Counter: @unchecked Sendable { var n = 0 }
let fired = Counter()
fence.onChange = { _ in fired.n += 1 }
fence.look(screen: .locked, console: .thisUser)
check(fence.snapshot.rawLocked && fence.snapshot.epoch == 0 && fired.n == 1, "raw locked")
fence.look(screen: .locked, console: .thisUser)
check(fence.snapshot.epoch == 0 && fired.n == 1, "a same look changes nothing")
fence.note(.screenUnlocked)
check(!fence.snapshot.rawLocked && fence.snapshot.epoch == 1 && fired.n == 2, "raw unlock at once")
fence.look(screen: .locked, console: .thisUser)
check(fence.snapshot.rawLocked && fence.snapshot.epoch == 1 && fired.n == 3,
      "the restored raw witness republishes without a second epoch change")
fence.look(screen: .locked, console: .otherUser)
check(!fence.snapshot.rawLocked && fence.snapshot.epoch == 2 && fired.n == 4, "console change")
fence.look(screen: .locked, console: .thisUser)
fence.look(screen: .unreadable, console: .thisUser)
check(fence.snapshot.epoch == 3, "unreadable is not locked")
fence.look(screen: .locked, console: .thisUser)
fence.note(.screenLocked)
check(fence.snapshot.rawLocked && fence.snapshot.epoch == 4, "a lock note is a new epoch")
fence.note(.offConsole)
check(!fence.snapshot.rawLocked && fence.snapshot.epoch == 5, "off console")

// MARK: Interactive view (host): the list's display offer, the device's input, the framebuffer, the picture, the channel

do {   // `screenSignInDisplay` only beside this user's own locked offer.
    var list = WindowList(macName: "Mac", windows: [], active: .none)
    list.screenSignIn = token; list.screenSignInDisplay = ScreenSignIn.displayGeneration
    check(LockPolicy.list(list, reading: .screenLocked).screenSignInDisplay == 1, "display kept beside the locked offer")
    check(LockPolicy.list(list, reading: .unlocked).screenSignInDisplay == nil, "display never unlocked")
    check(LockPolicy.list(list, reading: .offConsole).screenSignInDisplay == nil, "display never off console")
    check(LockPolicy.list(list, reading: .offConsole, offConsoleView: true).screenSignInDisplay == nil, "display never in the off-console view")
    var bare = list; bare.screenSignIn = nil
    check(LockPolicy.list(bare, reading: .screenLocked).screenSignInDisplay == nil, "display never without the offer")
}

typealias I = ScreenSignInScreen.Interaction
func key(_ down: UInt8, _ k: UInt32) -> Data { var d = Data([4, down, 0, 0]); d.appendU32(k); return d }
func ptr(_ mask: UInt8, _ x: UInt16, _ y: UInt16) -> Data { var d = Data([5, mask]); d.appendU16(x); d.appendU16(y); return d }
check(I(ptr(1, 0, 65535)) == .pointer(mask: 1, x: 0, y: 65535) && I(ptr(0, 7, 9)) != nil, "pointer taken")
check(I(ptr(2, 0, 0)) == nil && I(ptr(1, 0, 0) + Data([0])) == nil && I(ptr(1, 0, 0).dropLast()) == nil, "pointer mask and length")
check(I(key(1, 0x61)) == .key(down: true, keysym: 0x61) && I(key(0, 0xff0d)) == .key(down: false, keysym: 0xff0d), "key taken")
for k: UInt32 in [0xff08, 0xff09, 0xff1b, 0xffff, 0xff51, 0xff58, 0xffe1, 0xffe2, 0x0100_0416, 0xe9] {
    check(I(key(1, k)) != nil, "keysym \(String(k, radix: 16)) allowed")
}
for k: UInt32 in [0x1b, 0x0d, 0x7f, 0x9f, 0xffe3, 0xffe4, 0xffe5, 0xffe7, 0xffe9, 0xffeb, 0xffbe, 0x0100_d800, 0x0111_0000, 0xfe03] {
    check(I(key(1, k)) == nil, "keysym \(String(k, radix: 16)) refused")
}
check(I(key(2, 0x61)) == nil && I(Data([4, 1, 0, 1, 0, 0, 0, 0x61])) == nil && I(key(1, 0x61).dropLast()) == nil, "key layout")
check(I(Data([6, 0, 0, 0, 0, 0, 0, 1, 0x61])) == nil && I(Data()) == nil && I(Data([3, 0, 0, 0, 0, 0, 5, 0, 3, 0])) == nil,
      "no clipboard or update request as input")
for body in [ptr(1, 1, 2), key(1, 0x61), ptr(2, 0, 0), key(1, 0xffe3), key(1, 0xffe9), key(0, 0xff58)] {
    check((I(body) != nil) == ScreenSignIn.validInteraction(body), "the host takes exactly what the wire takes")
}

check(ScreenSignInScreen(width: 0, height: 10) == nil && ScreenSignInScreen(width: 16_385, height: 1) == nil
      && ScreenSignInScreen(width: 8000, height: 8000) == nil, "framebuffer bounds")
check(ScreenSignInScreen.map(0, 1440) == 0 && ScreenSignInScreen.map(65535, 1440) == 1439
      && ScreenSignInScreen.map(32768, 1441) == 720 && ScreenSignInScreen.map(65535, 1) == 0, "pointer mapping")

func rawRect(_ x: Int, _ y: Int, _ w: Int, _ h: Int, enc: UInt32 = 0, fill: (Int, Int) -> [UInt8]) -> Data {
    var d = Data(); d.appendU16(UInt16(x)); d.appendU16(UInt16(y)); d.appendU16(UInt16(w)); d.appendU16(UInt16(h)); d.appendU32(enc)
    for r in 0..<h { for c in 0..<w { d.append(contentsOf: fill(c, r)) } }
    return d
}
func update(_ rects: [Data]) -> Data { var d = Data([0, 0]); d.appendU16(UInt16(rects.count)); for r in rects { d.append(r) }; return d }
func px(_ s: ScreenSignInScreen, _ x: Int, _ y: Int) -> [UInt8] {
    let p = s.pixels!.advanced(by: y * s.bytesPerRow + x * 4).assumingMemoryBound(to: UInt8.self)
    return [p[0], p[1], p[2], p[3]]
}
do {
    let s = ScreenSignInScreen(width: 8, height: 4)!
    var setup = Data([0, 0, 0, 0, 32, 24, 0, 1, 0, 255, 0, 255, 0, 255, 16, 8, 0, 0, 0, 0, 2, 0, 0, 1, 0, 0, 0, 0])
    setup.append(contentsOf: [3, 0, 0, 0, 0, 0, 0, 8, 0, 4])
    check(s.setup() == setup, "SetPixelFormat 32-bit BGRX, SetEncodings Raw alone, a whole-screen request")
    check(s.request(incremental: true) == Data([3, 1, 0, 0, 0, 0, 0, 8, 0, 4]), "incremental request")
    check(s.input(.pointer(mask: 1, x: 65535, y: 0)) == Data([5, 1, 0, 7, 0, 0]), "pointer onto the screen")
    check(s.input(.key(down: true, keysym: 0xff0d)) == Data([4, 1, 0, 0, 0, 0, 0xff, 0x0d]), "key as it came")
    let msg = Data([2]) + Data([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0]) + Data([3, 0, 0, 0, 0, 0, 0, 4]) + Data("ab\0d".utf8)
        + update([rawRect(1, 1, 3, 2) { c, r in [UInt8(c), UInt8(r), 0xaa, 0] }, rawRect(0, 0, 0, 0) { _, _ in [] },
                  rawRect(7, 3, 1, 1) { _, _ in [9, 8, 7, 0] }])
    var i = 0
    while i < msg.count {   // byte by byte, then in odd pieces
        check(s.feed(msg.subdata(in: i..<(i + 1))), "feed byte \(i)")
        if i == msg.count - 2 { check(!s.betweenMessages, "mid-rectangle") }
        i += 1
    }
    check(s.updates == 1 && s.dirty && s.betweenMessages, "one whole update")
    check(px(s, 1, 1) == [0, 0, 0xaa, 0] && px(s, 3, 2) == [2, 1, 0xaa, 0] && px(s, 7, 3) == [9, 8, 7, 0]
          && px(s, 0, 0) == [0, 0, 0, 0], "raw pixels where they belong")
    s.taken(); check(!s.dirty, "taken")
    let again = update([rawRect(0, 0, 8, 4) { _, _ in [1, 2, 3, 4] }])
    for p in stride(from: 0, to: again.count, by: 7) { check(s.feed(again.subdata(in: p..<min(again.count, p + 7))), "chunk") }
    check(s.updates == 2 && px(s, 5, 3) == [1, 2, 3, 4], "chunked full update")
    s.discard()
    check(s.pixels == nil && !s.feed(Data([2])) && !s.dirty, "discarded: nothing more")
}
for (bad, what) in [(update([rawRect(6, 0, 3, 1) { _, _ in [0, 0, 0, 0] }]), "rect past the right edge"),
                    (update([rawRect(0, 3, 1, 2) { _, _ in [0, 0, 0, 0] }]), "rect past the bottom"),
                    (update([rawRect(0, 0, 1, 1, enc: 5) { _, _ in [0, 0, 0, 0] }]), "Hextile refused"),
                    (update([rawRect(0, 0, 1, 1, enc: 0xffff_ff21) { _, _ in [] }]), "DesktopSize pseudo refused"),
                    (Data([0xff]), "unknown message"), (Data([3, 0, 0, 0, 0, 0x10, 0, 1]), "cut text past its bound")] {
    let s = ScreenSignInScreen(width: 8, height: 4)!
    check(!s.feed(bad) && s.failed && !s.feed(Data([2])), what)
}

do {
    let main = CGRect(x: 0, y: 0, width: 2560, height: 1440)
    let adjacent = ScreenSignInDisplays.Layout(main: main, others: [main.offsetBy(dx: 2560, dy: 0)])
    check(adjacent.mainRegion(width: 5120, height: 1440) == .init(x: 0, y: 0, width: 2560, height: 1440)
          && adjacent.mainRegion(width: 10240, height: 2880) == .init(x: 0, y: 0, width: 5120, height: 2880),
          "the main display of a side-by-side Retina desktop uses its full width in either framebuffer scale")
    let offset = ScreenSignInDisplays.Layout(main: main, others: [main.offsetBy(dx: -2560, dy: -500)])
    check(offset.mainRegion(width: 5120, height: 1940) == .init(x: 2560, y: 500, width: 2560, height: 1440),
          "the main display maps relative to the top-left of the desktop")
    check(adjacent.mainRegion(width: 2560, height: 1440) == nil
          && ScreenSignInDisplays.Layout(main: main, others: [main]).mainRegion(width: 2560, height: 1440) == nil,
          "a framebuffer that cannot identify the main display has no shareable region")
    let region = ScreenSignInScreen.Region(x: 258, y: 257, width: 3, height: 3)
    let s = ScreenSignInScreen(width: 264, height: 262, region: region)!
    let area = Data([1, 2, 1, 1, 0, 3, 0, 3])
    check(s.width == 3 && s.height == 3 && s.bytesPerRow == 12, "picture dimensions are those of the selected display")
    check(s.setup().suffix(10) == Data([3, 0]) + area && s.request(incremental: true) == Data([3, 1]) + area,
          "initial and incremental requests select the same display")
    check(s.input(.pointer(mask: 0, x: 0, y: 0)) == ptr(0, 258, 257)
          && s.input(.pointer(mask: 1, x: 32768, y: 32768)) == ptr(1, 259, 258)
          && s.input(.pointer(mask: 1, x: 65535, y: 65535)) == ptr(1, 260, 259), "pointer maps within the selected display")
    let outside = update([rawRect(256, 256, 2, 6) { _, _ in [255, 255, 255, 0] }])
    for p in stride(from: 0, to: outside.count, by: 5) {
        check(s.feed(outside.subdata(in: p..<min(outside.count, p + 5))), "fragment outside the selected display")
    }
    check(s.updates == 1 && s.betweenMessages && !s.dirty, "an outside-only update advances the request without a picture")
    let crossing = update([
        rawRect(256, 256, 8, 6) { c, r in [UInt8(c), UInt8(r), 40, 0] },
        rawRect(260, 259, 3, 3) { _, _ in [50, 60, 70, 0] }
    ])
    for p in 0..<crossing.count {
        check(s.feed(crossing.subdata(in: p..<(p + 1))), "fragment crossing the selected display")
    }
    var expected = [[UInt8]]()
    for y in 1...3 {
        for x in 2...4 {
            expected.append([UInt8(x), UInt8(y), 40, 0])
        }
    }
    expected[8] = [50, 60, 70, 0]
    let pixels = (0..<9).map { px(s, $0 % 3, $0 / 3) }
    check(s.updates == 2 && s.betweenMessages && s.dirty && pixels == expected,
          "only the byte-fragmented intersection contributes pixels")
    if let image = ScreenSignInPicture.scaled(s), image.width == 3, image.height == 3,
       let bytes = image.dataProvider?.data as Data? {
        let colors = (0..<9).map { index in
            let offset = index / 3 * image.bytesPerRow + index % 3 * 4
            return Array(bytes[offset..<(offset + 3)])
        }
        check(colors == expected.map { Array($0.prefix(3)) }, "encoder renders the selected display's colors")
    } else {
        check(false, "encoder renders the selected display")
    }
    check(ScreenSignInScreen(width: 8_000, height: 8_000, region: region) != nil,
          "allocation limit applies to the selected display")
}

do {
    let region = ScreenSignInScreen.Region(x: 2, y: 1, width: 3, height: 2)
    for invalid in [ScreenSignInScreen.Region(x: -1, y: 1, width: 3, height: 2),
                    .init(x: 2, y: 1, width: 0, height: 2),
                    .init(x: 2, y: 1, width: Int.max, height: 2),
                    .init(x: 2, y: 3, width: 3, height: 2)] {
        check(ScreenSignInScreen(width: 8, height: 4, region: invalid) == nil, "out-of-bounds display refused")
    }
    let s = ScreenSignInScreen(width: 8, height: 4, region: region)!
    let bad = update([rawRect(7, 0, 2, 1) { _, _ in [255, 255, 255, 0] }])
    check(!s.feed(bad) && s.failed && !s.dirty && !s.feed(Data([2])),
          "invalid server rectangle fails even when it is entirely outside the selected display")
}

do {   // The filter, interactive: the size kept, what follows handed to the host's reader, never to the device.
    var r = ScreenSignInRFB(interactive: true)
    for s in happy { let o = s.fromServer ? r.fromServer(s.bytes) : r.fromDevice(s.bytes); check(o.fail == nil, "interactive handshake") }
    check(r.authenticated && r.hostClientInit() == Data([1]), "same shared ClientInit")
    let o = r.fromServer(serverInit() + Data([2, 2]))
    check(o.toPeer.isEmpty && o.screen == Data([2, 2]) && r.attached && r.serverSize! == (1440, 900), "ServerInit kept, bell handed on")
    let o2 = r.fromServer(Data(count: 9000))
    check(o2.toPeer.isEmpty && o2.screen.count == 9000 && o2.fail == nil, "updates pass to the reader whole")
    check(r.fromDevice(Data([5, 1, 0, 0, 0, 0])).toPeer.isEmpty, "device RFB bytes still never pass")
    var plain = run(happy).rfb
    _ = plain.hostClientInit()
    check(plain.fromServer(serverInit() + Data([2])).screen.isEmpty && plain.serverSize == nil, "authentication only: discarded")
}

do {   // The picture: aspect kept at 1280, a JPEG under the cap the codec takes.
    check(ScreenSignInPicture.size(width: 5120, height: 2880) == (1280, 720)
          && ScreenSignInPicture.size(width: 1000, height: 3000) == (427, 1280)
          && ScreenSignInPicture.size(width: 800, height: 600) == (800, 600), "picture size")
    let s = ScreenSignInScreen(width: 2560, height: 1600)!
    let u = update([rawRect(0, 0, 2560, 1600) { c, r in [UInt8(c & 0xff), UInt8(r & 0xff), UInt8((c ^ r) & 0xff), 0] }])
    check(s.feed(u), "big update")
    let img = ScreenSignInPicture.scaled(s)!
    check(img.width == 1280 && img.height == 800, "scaled to 1280")
    let jpeg = ScreenSignInPicture.jpeg(img)!
    check(jpeg.count <= ScreenSignIn.maxPictureBytes && F(op: .picture, token: token, body: jpeg).bodyIsValid, "JPEG under the cap")
    let tight = ScreenSignInPicture.jpeg(img, cap: 20_000)
    check(tight.map { $0.count <= 20_000 } ?? true, "a tighter cap shrinks or gives none")
    s.discard()
    check(ScreenSignInPicture.scaled(s) == nil, "nothing from a discarded framebuffer")
}

do {   // The interactive channel.
    let jpeg = Data([0xff, 0xd8, 1, 2, 0xff, 0xd9])
    var c = ScreenSignInPolicy.Channel(token: token, connection: idA, stamp: s1, openedAt: 0, interactive: true)
    _ = c.ready()
    check(c.picture(jpeg, now: 1).isEmpty, "no picture before the account")
    if case .frames(let f) = c.fromDevice(F(op: .interaction, token: token, body: ptr(1, 0, 0)), now: 1) {
        check(f == [F.error(.denied, token: token)], "no input before the account")
    } else { check(false, "input before the account") }
    c = ScreenSignInPolicy.Channel(token: token, connection: idA, stamp: s1, openedAt: 0, interactive: true); _ = c.ready()
    _ = c.toDevice(Data([0, 0, 0, 0]), now: 5)                  // the result, outstanding
    c.authenticated(now: 5)
    check(c.state == .interactive && c.accepted, "interactive after the account")
    check(!c.mayPicture(now: 5) && c.picture(jpeg, now: 5).isEmpty, "the result's data first")
    if case .frames(let f) = c.fromDevice(F(op: .data, token: token, body: Data([1])), now: 5) {
        check(f == [F(op: .ack, token: token)], "device ClientInit acked, dropped")
    }
    _ = c.fromDevice(F(op: .ack, token: token), now: 5.1)
    check(c.fromDevice(F(op: .interaction, token: token, body: key(1, 0x61)), now: 5.1) == .frames([]) && c.state == .interactive,
          "no input routed before any picture")
    check(c.picture(jpeg, now: 5.1) == [F(op: .picture, token: token, body: jpeg)], "one picture")
    check(c.fromDevice(F(op: .interaction, token: token, body: key(1, 0x61)), now: 5.15) == .frames([]),
          "no input routed before the first picture's ack")
    check(c.picture(jpeg, now: 9).isEmpty, "one outstanding")
    _ = c.fromDevice(F(op: .ack, token: token), now: 5.2)
    check(c.picture(jpeg, now: 5.2).isEmpty && c.picture(jpeg, now: 5.31).count == 1, "the interval")
    _ = c.fromDevice(F(op: .ack, token: token), now: 5.4)
    check(c.picture(Data([1, 2, 3, 4]), now: 6).isEmpty, "never a body the codec refuses")
    check(c.fromDevice(F(op: .interaction, token: token, body: key(1, 0x61)), now: 6) == .input(.key(down: true, keysym: 0x61)), "input")
    check(c.fromDevice(F(op: .interaction, token: token, body: key(1, 0xffe3)), now: 6) == .frames([F.error(.denied, token: token)]),
          "a key the host does not take ends it")
    c = ScreenSignInPolicy.Channel(token: token, connection: idA, stamp: s1, openedAt: 0, interactive: true); _ = c.ready()
    c.authenticated(now: 10)
    check(c.tick(now: 29.9).isEmpty && c.tick(now: 30) == [F.error(.timeout, token: token)], "no picture in time")
    c = ScreenSignInPolicy.Channel(token: token, connection: idA, stamp: s1, openedAt: 0, interactive: true); _ = c.ready()
    c.authenticated(now: 10); _ = c.picture(jpeg, now: 11); _ = c.fromDevice(F(op: .ack, token: token), now: 11)
    check(c.tick(now: 129.9).isEmpty && c.tick(now: 130) == [F.error(.locked, token: token)], "the hard limit: locked")
    c = ScreenSignInPolicy.Channel(token: token, connection: idA, stamp: s1, openedAt: 0, interactive: true); _ = c.ready()
    c.authenticated(now: 10); _ = c.picture(jpeg, now: 11)
    check(c.unlocked() == [F(op: .close, token: token)] && c.picture(jpeg, now: 99).isEmpty, "an unlock closes; nothing after")
    c = ScreenSignInPolicy.Channel(token: token, connection: idA, stamp: s1, openedAt: 0, interactive: true); _ = c.ready()
    c.authenticated(now: 10); c.screenGone(now: 50)
    check(c.state == .waitingForUnlock && c.tick(now: 59.9).isEmpty && c.tick(now: 60) == [F.error(.locked, token: token)],
          "the screen gone: the plain wait")
    c = ScreenSignInPolicy.Channel(token: token, connection: idA, stamp: s1, openedAt: 0, interactive: true); _ = c.ready()
    c.authenticated(now: 10)
    var flood: ScreenSignInPolicy.Channel.DeviceAction = .frames([])
    _ = c.picture(jpeg, now: 11); _ = c.fromDevice(F(op: .ack, token: token), now: 11)
    for _ in 0...ScreenSignInPolicy.maxInteractionsPerSecond { flood = c.fromDevice(F(op: .interaction, token: token, body: ptr(0, 1, 1)), now: 20.5) }
    check(flood == .frames([F.error(.denied, token: token)]), "an input flood ends it")
    // Authentication only: no picture, no input, the old wait and reason.
    var a = ScreenSignInPolicy.Channel(token: token, connection: idA, stamp: s1, openedAt: 0); _ = a.ready(); a.authenticated(now: 10)
    check(a.state == .waitingForUnlock && a.picture(jpeg, now: 11).isEmpty, "authentication only shows nothing")
    check(a.fromDevice(F(op: .interaction, token: token, body: ptr(0, 1, 1)), now: 11) == .frames([F.error(.denied, token: token)]),
          "authentication only takes no input")
    a = ScreenSignInPolicy.Channel(token: token, connection: idA, stamp: s1, openedAt: 0); _ = a.ready(); a.authenticated(now: 10)
    check(a.tick(now: 20) == [F.error(.locked, token: token)], "authentication only: 10 s, locked")
    var d = ScreenSignInPolicy.Channel(token: token, connection: idA, stamp: s1, openedAt: 0, interactive: true); _ = d.ready()
    check(d.fromDevice(F(op: .picture, token: token, body: jpeg), now: 1) == .frames([F.error(.denied, token: token)]),
          "a device picture ends it")
}

do {   // The whole interactive attempt, as the relay composes it: handshake, screen, picture, input onto the screen.
    var c = ScreenSignInPolicy.Channel(token: token, connection: idA, stamp: s1, openedAt: 0, interactive: true)
    var rfb = ScreenSignInRFB(interactive: true)
    var screen: ScreenSignInScreen?
    var toDevice: [F] = [], toServer = Data()
    func serverSays(_ d: Data) {
        let o = rfb.fromServer(d)
        toDevice += c.toDevice(o.toPeer, now: 1)
        if rfb.authenticated, c.state == .relaying { c.authenticated(now: 1); if let i = rfb.hostClientInit() { toServer.append(i) } }
        if screen == nil, let size = rfb.serverSize { screen = ScreenSignInScreen(width: size.width, height: size.height); toServer.append(screen!.setup()) }
        if !o.screen.isEmpty { check(screen!.feed(o.screen), "screen bytes") }
    }
    func deviceSays(_ d: Data) {
        if case .write(let b) = c.fromDevice(F(op: .data, token: token, body: d), now: 1) { toServer.append(rfb.fromDevice(b).toPeer); toDevice += c.deviceDataWritten() }
    }
    func acks() { if case .frames(let f) = c.fromDevice(F(op: .ack, token: token), now: 1) { toDevice += f } }
    toDevice += c.ready(body: Data("synthetic".utf8))
    serverSays(v889); acks(); deviceSays(v38)
    serverSays(Data([3, 1, 2, 30])); acks(); deviceSays(Data([30]))
    serverSays(ardParams()); acks(); deviceSays(credentialBlock)
    serverSays(Data([0, 0, 0, 0])); acks()
    let before = toServer.count
    serverSays(serverInit() + update([rawRect(0, 0, 4, 4) { _, _ in [10, 20, 30, 0] }]))
    check(c.state == .interactive && screen?.width == 1440 && screen?.updates == 1, "interactive screen attached")
    check(toServer.subdata(in: before..<toServer.count) == screen!.setup(), "host setup after ServerInit")
    let pic = ScreenSignInPicture.jpeg(ScreenSignInPicture.scaled(screen!)!)!
    toDevice += c.picture(pic, now: 2)
    acks()
    check(toDevice.last?.op == .picture && toDevice.filter { $0.op == .data }.map(\.body).reduce(Data(), +)
          == v38 + Data([1, 30]) + ardParams() + Data([0, 0, 0, 0]), "the device: the handshake, then pictures, no RFB of the screen")
    if case .input(let i) = c.fromDevice(F(op: .interaction, token: token, body: ptr(1, 65535, 65535)), now: 2) {
        check(screen!.input(i) == Data([5, 1, 0x05, 0x9f, 0x03, 0x83]), "a tap at the corner lands at 1439,899")
    } else { check(false, "input taken") }
}

if failures > 0 { print("screen-sign-in: \(failures) failed"); exit(1) }
print("screen-sign-in: every check passed")
