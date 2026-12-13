import CryptoKit
import Foundation

func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
func unhex(_ text: String) -> Data {
    var out = Data()
    let bytes = Array(text.utf8)
    if bytes.count % 2 != 0 { fail("odd hex") }
    var i = 0
    while i < bytes.count {
        let pair = String(bytes: [bytes[i], bytes[i + 1]], encoding: .utf8) ?? ""
        guard let value = UInt8(pair, radix: 16) else { fail("bad hex") }
        out.append(value)
        i += 2
    }
    return out
}


extension Optional {
    func orDie(_ message: String) -> Wrapped {
        if let self { return self }
        fail(message)
    }
}

func fail(_ message: String) -> Never {
    fputs("approval: \(message)\n", stderr)
    exit(1)
}

struct Bag {
    var hexes: [String: Data] = [:]
    var nums: [String: UInt64] = [:]
    var texts: [String: String] = [:]
    mutating func add(_ name: String, _ data: Data) { hexes[name] = data }
    mutating func add(_ name: String, _ number: UInt64) { nums[name] = number }
    mutating func add(_ name: String, _ text: String) { texts[name] = text }
    func data(_ name: String) -> Data { hexes[name] .orDie("missing \(name)") }
    func num(_ name: String) -> UInt64 { nums[name] .orDie("missing \(name)") }
    func text(_ name: String) -> String { texts[name] .orDie("missing \(name)") }
    func render() -> String {
        var lines: [String] = []
        for (name, value) in hexes.sorted(by: { $0.key < $1.key }) { lines.append("hex \(name) \(hex(value))") }
        for (name, value) in nums.sorted(by: { $0.key < $1.key }) { lines.append("u64 \(name) \(value)") }
        for (name, value) in texts.sorted(by: { $0.key < $1.key }) { lines.append("text \(name) \(value)") }
        return lines.joined(separator: "\n") + "\n"
    }
    static func parse(_ text: String) -> Bag {
        var bag = Bag()
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            if parts.count != 3 { fail("bad vector line") }
            let kind = String(parts[0]), name = String(parts[1]), value = String(parts[2])
            if kind == "hex" { bag.hexes[name] = unhex(value) }
            else if kind == "u64" { bag.nums[name] = UInt64(value) .orDie("bad number") }
            else if kind == "text" { bag.texts[name] = value }
            else { fail("bad kind") }
        }
        return bag
    }
}

func scalar(_ hexText: String) -> P256.Signing.PrivateKey {
    (try? P256.Signing.PrivateKey(rawRepresentation: unhex(hexText))) .orDie("test key rejected")
}

func makeVectors() -> Bag {
    let key = scalar("C9AFA9D845BA75166B5C215767B1D6934E50C3DB36E89B127B8A622B120F6721")
    let other = scalar(hex(Data(SHA256.hash(data: Data("AppShare-Approval-Test-Key-v1".utf8)))))
    let spki = key.publicKey.derRepresentation
    if spki.count != 91 { fail("spki \(spki.count)") }
    let mac = Data(repeating: 0x11, count: 32)
    let pin = Data(repeating: 0x22, count: 32)
    let issued: UInt64 = 1_700_000_000_000
    let command = "echo a\nb\\c"
    let challenge = ApproveChallenge(purpose: 1, macFingerprint: mac, devicePin: pin,
                                     approvalFingerprint: ApprovalCrypto.fingerprint(spki), nonce: Data(repeating: 0x5a, count: 32),
                                     issuedAt: issued, expiresAt: issued + 30_000, uid: 501, pid: 4321,
                                     service: "sudo", user: "alex", targetUser: "root", tty: "/dev/ttys001",
                                     command: command, requestedBy: ["zsh", "Terminal"])
    let raw = ApprovalCodec.encodeApprove(challenge) .orDie("encode")
    let sig = (try? key.signature(for: raw).derRepresentation) .orDie("sign")
    var expired = challenge
    expired.issuedAt = issued - 60_000
    expired.expiresAt = expired.issuedAt + 30_000
    expired.nonce = Data(repeating: 0x5b, count: 32)
    let expiredRaw = ApprovalCodec.encodeApprove(expired) .orDie("expired")
    let expiredSig = (try? key.signature(for: expiredRaw).derRepresentation) .orDie("expired sign")
    var wrong = raw
    wrong[wrong.index(wrong.startIndex, offsetBy: 148)] ^= 0x01
    var badDomain = raw
    badDomain[badDomain.startIndex] = UInt8(ascii: "X")
    let enroll = EnrollChallenge(macFingerprint: mac, devicePin: pin, nonce: Data(repeating: 0x44, count: 32),
                                 issuedAt: issued, expiresAt: issued + 30_000)
    let enrollRaw = ApprovalCodec.encodeEnroll(enroll) .orDie("enroll")
    let enrollSig = (try? key.signature(for: enrollRaw).derRepresentation) .orDie("enroll sign")
    let requestID = Data([1, 2, 3, 4, 5, 6, 7, 8])
    let frameRequest = ApprovalCodec.encodeFrame(op: .request, requestID: requestID, body: raw) .orDie("frame")
    let frameApprove = ApprovalCodec.encodeFrame(op: .approve, requestID: requestID, body: sig) .orDie("approve frame")
    let frameDecline = ApprovalCodec.encodeFrame(op: .decline, requestID: requestID, body: Data()) .orDie("decline")
    let frameEnroll = ApprovalCodec.encodeFrame(op: .enrollBegin, requestID: requestID, body: enrollRaw) .orDie("enroll frame")
    let enrollKey = ApprovalCodec.encodeEnrollKey(spki: spki, signature: enrollSig, attestation: Data()) .orDie("enroll key")
    let frameKey = ApprovalCodec.encodeFrame(op: .enrollKey, requestID: requestID, body: enrollKey) .orDie("key frame")
    let record = ApprovalRecord(uid: 501, macFingerprint: mac, devicePin: pin, approvalSPKI: spki, platform: "ios",
                                protection: "secureEnclave", enrolledAt: issued, displayName: "iPhone")
    let plist = record.xml() .orDie("plist")
    let before = "auth sufficient pam_tid.so\nauth required pam_opendirectory.so\n"
    let after = ApprovalSudoLocal.insert(before) .orDie("insert")
    let removed = ApprovalSudoLocal.remove(after) .orDie("remove")
    let log = ApprovalLog.line(id: requestID, purpose: "sudo", outcome: .approved, device: "iPhone", durationMs: 12) .orDie("log")
    let digest = Data(repeating: 0xab, count: 32)
    let description = ApprovalAttestation.keyDescription(challenge: Data("enroll".utf8), digest: digest) .orDie("der")
    var bag = Bag()
    bag.add("spki", spki)
    bag.add("x963", key.publicKey.x963Representation)
    bag.add("sudo_challenge", raw)
    bag.add("sudo_sig", sig)
    bag.add("expired_challenge", expiredRaw)
    bag.add("expired_sig", expiredSig)
    bag.add("wrong_nonce", wrong)
    bag.add("other_spki", other.publicKey.derRepresentation)
    bag.add("truncated", raw.prefix(40))
    bag.add("oversize", Data(repeating: 1, count: 8193))
    bag.add("bad_domain", badDomain)
    bag.add("enroll_challenge", enrollRaw)
    bag.add("enroll_sig", enrollSig)
    bag.add("frame_request", frameRequest)
    bag.add("frame_approve", frameApprove)
    bag.add("frame_decline", frameDecline)
    bag.add("frame_enroll", frameEnroll)
    bag.add("frame_key", frameKey)
    bag.add("plist", Data(plist.utf8))
    bag.add("sudo_before", Data(before.utf8))
    bag.add("sudo_after", Data(after.utf8))
    bag.add("sudo_removed", Data(removed.utf8))
    bag.add("command", Data(command.utf8))
    bag.add("key_description", description)
    bag.add("digest", digest)
    bag.add("request_id", requestID)
    bag.add("issued", issued)
    bag.add("expires", issued + 30_000)
    bag.add("now", issued + 1_000)
    bag.add("expired_now", expired.expiresAt + 1)
    bag.add("uid", UInt64(501))
    bag.add("pid", UInt64(4321))
    bag.add("service", "sudo")
    bag.add("user", "alex")
    bag.add("target", "root")
    bag.add("tty", "/dev/ttys001")
    bag.add("requested0", "zsh")
    bag.add("requested1", "Terminal")
    bag.add("comparison", ApprovalCompare.code(challenge: raw, spki: spki))
    bag.add("log_line", log)
    bag.add("module_path", ApprovalPolicy.modulePath)
    bag.add("sudo_line", ApprovalPolicy.sudoLocalLine)
    bag.add("device", "iPhone")
    return bag
}

func check(_ bag: Bag) {
    if ApprovalPolicy.typesMacPassword || ApprovalPolicy.passwordFallbackImplemented { fail("password typing is implemented") }
    if ApprovalPolicy.enrollRight != "dev.appshare.approval.enroll" { fail("enroll right") }
    let broker = ApprovalBroker()
    if broker.submit(frame: bag.data("frame_request"), hosts: 0, now: bag.num("now")) != 1 { fail("broker no host") }
    if broker.submit(frame: bag.data("frame_request"), hosts: 1, now: bag.num("now")) != 2 { fail("broker waiting") }
    if broker.submit(frame: bag.data("frame_request"), hosts: 1, now: bag.num("now")) != 0 { fail("broker busy") }
    broker.phone(bag.data("frame_approve"))
    let signed = broker.collect(id: bag.data("request_id"), waitMs: 50)
    if signed.status != 5 || signed.signature != bag.data("sudo_sig") { fail("broker signature") }
    let declined = ApprovalBroker()
    if declined.submit(frame: bag.data("frame_request"), hosts: 1, now: bag.num("now")) != 2 { fail("broker decline submit") }
    declined.phone(bag.data("frame_decline"))
    if declined.collect(id: bag.data("request_id"), waitMs: 50).status != 3 { fail("broker decline") }
    let quiet = ApprovalBroker()
    if quiet.submit(frame: bag.data("frame_request"), hosts: 1, now: bag.num("now")) != 2 { fail("broker quiet submit") }
    if quiet.collect(id: bag.data("request_id"), waitMs: 40).status != 4 { fail("broker timeout") }
    let limited = ApprovalBroker()
    for _ in 0..<6 {
        if limited.submit(frame: bag.data("frame_request"), hosts: 0, now: bag.num("now")) != 1 { fail("broker rate") }
    }
    if limited.submit(frame: bag.data("frame_request"), hosts: 1, now: bag.num("now")) != 0 { fail("broker limited") }
    if bag.text("module_path") != "/usr/local/libexec/appshare/pam_appshare.so" { fail("module path") }
    if bag.text("sudo_line") != "auth sufficient " + bag.text("module_path") { fail("sudo line") }
    if ApprovalSudoLocal.block.contains("/usr/local/lib/pam/") { fail("unsafe module directory") }
    let raw = bag.data("sudo_challenge")
    let parsed = ApprovalCodec.parseApprove(raw) .orDie("parse")
    if parsed.uid != UInt32(bag.num("uid")) || parsed.pid != UInt32(bag.num("pid")) { fail("uid") }
    if parsed.service != bag.text("service") || parsed.user != bag.text("user") || parsed.targetUser != bag.text("target") { fail("names") }
    if parsed.tty != bag.text("tty") || parsed.command != String(data: bag.data("command"), encoding: .utf8) { fail("command") }
    if parsed.requestedBy != [bag.text("requested0"), bag.text("requested1")] { fail("requested") }
    if parsed.issuedAt != bag.num("issued") || parsed.expiresAt != bag.num("expires") { fail("window") }
    if ApprovalCodec.encodeApprove(parsed) != raw { fail("re-encode") }
    if !ApprovalCrypto.verify(spki: bag.data("spki"), message: raw, signature: bag.data("sudo_sig")) { fail("verify") }
    if ApprovalCrypto.verify(spki: bag.data("other_spki"), message: raw, signature: bag.data("sudo_sig")) { fail("other key") }
    if ApprovalCrypto.verify(spki: bag.data("spki"), message: bag.data("wrong_nonce"), signature: bag.data("sudo_sig")) { fail("wrong nonce") }
    let expired = bag.data("expired_challenge")
    if !ApprovalCrypto.verify(spki: bag.data("spki"), message: expired, signature: bag.data("expired_sig")) { fail("expired crypto") }
    let allow = ApprovalFacts(parsed: true, purpose: 1, serviceIsSudo: true, issuedAt: bag.num("issued"), expiresAt: bag.num("expires"),
                              now: bag.num("now"), nonceMatch: true, signatureOK: true, postureOK: true, enrolled: true, rateOK: true, outstanding: false)
    if ApprovalGate.decide(allow) != .allow { fail("allow") }
    var timed = allow
    timed.issuedAt = (ApprovalCodec.parseApprove(expired) .orDie("expired parse")).issuedAt
    timed.expiresAt = (ApprovalCodec.parseApprove(expired) .orDie("expired parse")).expiresAt
    timed.now = bag.num("expired_now")
    if ApprovalGate.decide(timed) != .ignore(.timeout) { fail("timeout") }
    var locked = allow
    locked.postureOK = false
    locked.signatureOK = true
    if ApprovalGate.decide(locked) != .ignore(.locked) { fail("locked must not allow") }
    var missing = allow
    missing.enrolled = false
    if ApprovalGate.decide(missing) != .ignore(.noApprover) { fail("no approver") }
    var badSig = allow
    badSig.signatureOK = false
    if ApprovalGate.decide(badSig) != .ignore(.error) { fail("bad sig") }
    if ApprovalCodec.parseApprove(bag.data("truncated")) != nil || ApprovalCodec.parseApprove(bag.data("bad_domain")) != nil { fail("reject") }
    if ApprovalCodec.parseApprove(bag.data("oversize")) != nil { fail("oversize") }
    if ApprovalCodec.parseEnroll(bag.data("enroll_challenge")) == nil { fail("enroll") }
    if !ApprovalCrypto.verify(spki: bag.data("spki"), message: bag.data("enroll_challenge"), signature: bag.data("enroll_sig")) { fail("enroll sig") }
    if ApprovalCodec.parseFrame(bag.data("frame_request"))?.op != .request { fail("frame request") }
    if ApprovalCodec.parseFrame(bag.data("frame_approve"))?.body != bag.data("sudo_sig") { fail("frame approve") }
    if ApprovalCodec.parseFrame(bag.data("frame_decline"))?.op != .decline { fail("frame decline") }
    if ApprovalCompare.code(challenge: raw, spki: bag.data("spki")) != bag.text("comparison") { fail("comparison") }
    if String(data: bag.data("plist"), encoding: .utf8).flatMap(ApprovalRecord.parse)?.xml() != String(data: bag.data("plist"), encoding: .utf8) { fail("plist") }
    let before = String(data: bag.data("sudo_before"), encoding: .utf8) ?? ""
    if ApprovalSudoLocal.insert(before) != String(data: bag.data("sudo_after"), encoding: .utf8) { fail("insert bytes") }
    if ApprovalSudoLocal.insert(String(data: bag.data("sudo_after"), encoding: .utf8) ?? "") != String(data: bag.data("sudo_after"), encoding: .utf8) { fail("idempotent") }
    if ApprovalSudoLocal.remove(String(data: bag.data("sudo_after"), encoding: .utf8) ?? "") != String(data: bag.data("sudo_removed"), encoding: .utf8) { fail("remove") }
    let dir = NSTemporaryDirectory() + "appshare-sudo-local-\(getpid())"
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let file = dir + "/sudo_local"
    try? before.write(toFile: file, atomically: true, encoding: .utf8)
    if ApprovalSudoLocal.forbidden(file) || !ApprovalSudoLocal.forbidden("/etc/pam.d/sudo_local") { fail("path guard") }
    if !ApprovalSudoLocal.apply(to: file, enable: true) { fail("temp insert") }
    let written = (try? String(contentsOfFile: file, encoding: .utf8)) ?? ""
    if written != String(data: bag.data("sudo_after"), encoding: .utf8) { fail("temp bytes") }
    if !ApprovalSudoLocal.apply(to: file, enable: false) { fail("temp remove") }
    try? FileManager.default.removeItem(atPath: dir)
    if ApprovalLog.line(id: bag.data("request_id"), purpose: "sudo", outcome: .approved, device: bag.text("device"), durationMs: 12) != bag.text("log_line") { fail("log") }
    if ApprovalLog.sanitizeDevice("sudo/bin") != "-" { fail("log shape") }
    if ApprovalLog.line(id: bag.data("request_id"), purpose: "sudo", outcome: .approved, device: "ok", durationMs: 1) == nil { fail("log line") }
    let root = ApprovalPathFact(uid: 0, mode: 0o755, kind: .directory)
    var facts = Array(repeating: root, count: 5) + [ApprovalPathFact(uid: 0, mode: 0o444, kind: .file)]
    if !ApprovalPath.allows(facts) { fail("path allows") }
    facts[2] = ApprovalPathFact(uid: 501, mode: 0o775, kind: .directory)
    if ApprovalPath.allows(facts) { fail("path refuses a user-writable component") }
    facts = Array(repeating: root, count: 6)
    facts[5] = ApprovalPathFact(uid: 0, mode: 0o755, kind: .symlink)
    if ApprovalPath.allows(facts) { fail("symlink") }
    let auth = ApprovalAttestation.parseKeyDescription(bag.data("key_description")) .orDie("der parse")
    if !ApprovalAttestation.androidMayEnroll(auth, expectedDigest: bag.data("digest")) { fail("android policy") }
    if ApprovalAttestation.androidMayEnroll(auth, expectedDigest: nil) || ApprovalAttestation.androidMayEnroll(auth, expectedDigest: Data(repeating: 1, count: 32)) { fail("unpinned digest") }
    if ApprovalAttestation.chainTrusted([]) || ApprovalAttestation.chainTrusted([Data([0x01, 0x02])]) { fail("chain") }
    if ApprovalAttestation.chainResult([Data([0x30, 0x00])]) != .rootAbsent { fail("root absent") }
    if ApprovalAttestation.chainResult([]) != .malformed { fail("malformed chain") }
    if ApprovalAttestation.chainTrusted([Data([0x30, 0x00])]) { fail("root absent is not trusted") }
    if ApprovalAttestation.canAdvertise() { fail("unpinned android must not advertise") }
    var debugAuth = auth
    debugAuth.packageName = ApprovalAttestation.debugPackageName
    if !ApprovalAttestation.androidMayEnroll(debugAuth, expectedDigest: bag.data("digest")) { fail("debug package") }
    debugAuth.packageName = "other.app"
    if ApprovalAttestation.androidMayEnroll(debugAuth, expectedDigest: bag.data("digest")) { fail("foreign package") }
    let moduleRoot = NSTemporaryDirectory() + "appshare-module-root-\(getpid())"
    try? FileManager.default.removeItem(atPath: moduleRoot)
    let moduleDir = moduleRoot + "/usr/local/libexec/appshare"
    try? FileManager.default.createDirectory(atPath: moduleDir, withIntermediateDirectories: true)
    let moduleFile = moduleDir + "/pam_appshare.so"
    FileManager.default.createFile(atPath: moduleFile, contents: Data([0x00]))
    try? FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: moduleFile)
    let live = ApprovalPath.inspect(root: moduleRoot)
    if live.count != ApprovalPolicy.installComponents.count { fail("inspect count") }
    if live.last?.kind != .file { fail("inspect file") }
    if ((live.last?.mode ?? 0) & UInt16(0o022)) == 0 { fail("inspect mode") }
    if ApprovalPath.allows(live) { fail("user tree must be refused") }
    let sudoDir = NSTemporaryDirectory() + "appshare-sudo-enable-\(getpid())"
    try? FileManager.default.createDirectory(atPath: sudoDir, withIntermediateDirectories: true)
    let sudoFile = sudoDir + "/sudo_local"
    let beforeText = String(data: bag.data("sudo_before"), encoding: .utf8) ?? ""
    try? beforeText.write(toFile: sudoFile, atomically: true, encoding: .utf8)
    if ApprovalEnable.prepare(moduleRoot: moduleRoot, sudoLocal: sudoFile, enable: true) { fail("prepare must refuse") }
    if (try? String(contentsOfFile: sudoFile, encoding: .utf8)) != beforeText { fail("prepare wrote sudo_local") }
    let linkRoot = NSTemporaryDirectory() + "appshare-module-link-\(getpid())"
    try? FileManager.default.removeItem(atPath: linkRoot)
    try? FileManager.default.createDirectory(atPath: linkRoot + "/usr/local/libexec", withIntermediateDirectories: true)
    try? FileManager.default.createSymbolicLink(atPath: linkRoot + "/usr/local/libexec/appshare", withDestinationPath: moduleDir)
    let linked = ApprovalPath.inspect(root: linkRoot)
    if !linked.contains(where: { $0.kind == .symlink }) { fail("symlink fact") }
    if ApprovalPath.allows(linked) { fail("symlink allows") }
    let absent = ApprovalPath.inspect(root: NSTemporaryDirectory() + "appshare-module-missing-\(getpid())")
    if !absent.contains(where: { $0.kind == .missing }) { fail("missing fact") }
    if ApprovalPath.allows(absent) { fail("missing allows") }
    let plistText = String(data: bag.data("plist"), encoding: .utf8) .orDie("plist text")
    let record = ApprovalRecord.parse(plistText) .orDie("plist record")
    let approvers = NSTemporaryDirectory() + "appshare-approvers-\(getpid())"
    if !ApprovalEnrollment.persist(record, directory: approvers) { fail("plist write") }
    let stored = (try? String(contentsOfFile: approvers + "/\(record.uid).plist", encoding: .utf8)).flatMap(ApprovalRecord.parse)
    if stored != record { fail("plist read") }
    try? FileManager.default.removeItem(atPath: moduleRoot)
    try? FileManager.default.removeItem(atPath: sudoDir)
    try? FileManager.default.removeItem(atPath: linkRoot)
    try? FileManager.default.removeItem(atPath: approvers)
    var memory = ApprovalNonceMemory()
    if !ApprovalPhone.maySign(issuedAt: bag.num("issued"), expiresAt: bag.num("expires"), now: bag.num("now"), nonce: parsed.nonce, memory: &memory) { fail("phone sign") }
    if ApprovalPhone.maySign(issuedAt: bag.num("issued"), expiresAt: bag.num("expires"), now: bag.num("now"), nonce: parsed.nonce, memory: &memory) { fail("nonce replay") }
    var rate = ApprovalRateLimit()
    if !(0..<6).allSatisfy({ _ in rate.allow(now: bag.num("now")) }) || rate.allow(now: bag.num("now")) { fail("rate") }
    if !ApprovalPosture(reading: .unlocked, ssh: false, consoleUID: 501, requestUID: 501).allows { fail("posture") }
    if ApprovalPosture(reading: .screenLocked, ssh: false, consoleUID: 501, requestUID: 501).allows { fail("locked posture") }
    if ApprovalPosture(reading: .unlocked, ssh: true, consoleUID: 501, requestUID: 501).allows { fail("ssh") }
    if ApprovalPosture(reading: .unestablished, ssh: false, consoleUID: nil, requestUID: 501).allows { fail("console") }
    var mutated = 0
    var rejected = 0
    let scratch = raw
    for step in 0..<200 {
        var copy = scratch
        if step % 3 == 0, !copy.isEmpty { copy.removeLast() }
        else if step % 3 == 1 { copy.append(UInt8(step)) }
        else if !copy.isEmpty {
            let index = copy.index(copy.startIndex, offsetBy: step % copy.count)
            copy[index] ^= 0xff
        }
        mutated += 1
        if ApprovalCodec.parseApprove(copy) == nil { rejected += 1 }
    }
    if mutated != 200 || rejected < 1 { fail("fuzz") }
    if ApprovalCodec.parseApprove(raw.prefix(10)) != nil { fail("truncation") }
}

let bag = makeVectors()
let args = CommandLine.arguments
if let flag = args.firstIndex(of: "--write"), flag + 1 < args.count {
    try bag.render().write(toFile: args[flag + 1], atomically: true, encoding: .utf8)
}
let path = args.last ?? ""
if !path.hasSuffix("vectors.txt") { fail("vectors path") }
let loaded = Bag.parse((try? String(contentsOfFile: path, encoding: .utf8)) .orDie("read vectors"))
// CryptoKit ECDSA nonces are random, so signature bytes are frozen in vectors.txt.
// Every other field must match a fresh encode.
let signedNames: Set<String> = ["sudo_sig", "expired_sig", "enroll_sig", "frame_approve", "frame_key"]
func stable(_ item: Bag) -> String {
    var copy = item
    for name in signedNames { copy.hexes.removeValue(forKey: name) }
    return copy.render()
}
if stable(loaded) != stable(bag) { fail("vectors differ from the codec") }
for name in signedNames where loaded.hexes[name] == nil { fail("missing \(name)") }
check(loaded)
fputs("approval: swift ok\n", stdout)
