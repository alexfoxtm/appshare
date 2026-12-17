import CryptoKit
import Darwin
import Foundation
import os

/// Phone approval for sudo (design.md sections 3 and 4). The phone signs one challenge.
/// This process never stores, types, logs, or sends the Mac password.
public enum ApprovalPolicy {
    public static let typesMacPassword = false
    public static let passwordFallbackImplemented = false
    public static let defaultTimeoutMs: UInt64 = 30_000
    public static let minTimeoutMs: UInt64 = 10_000
    public static let maxTimeoutMs: UInt64 = 60_000
    public static let skewMs: UInt64 = 120_000
    public static let maxChallenge = 8192
    public static let maxFrame = 12288
    public static let maxTLV = 512
    public static let maxRequestedBy = 8
    public static let headerLength = 173
    public static let enrollLength = 131
    public static let spkiLength = 91
    public static let fingerprintLength = 32
    public static let signatureMax = 128
    public static let attestationMax = 4096
    public static let ratePerMinute = 6
    public static let purposeSudo: UInt8 = 1
    public static let purposeRight: UInt8 = 2
    /// Intended install path. `/usr/local/lib` on this Mac is not root-safe, so the module does not live there.
    public static let modulePath = "/usr/local/libexec/appshare/pam_appshare.so"
    public static let sudoLocalLine = "auth sufficient /usr/local/libexec/appshare/pam_appshare.so"
    /// Authorization right for enrollment. The system dialog asks; this process does not type the password.
    public static let enrollRight = "dev.appshare.approval.enroll"
    public static let approveDomain = Data("AppShare-Approve-v1\u{0}".utf8)
    public static let enrollDomain = Data("AppShare-Enroll-v1\u{0}".utf8)
    public static let p256Prefix = Data([
        0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01,
        0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00,
    ])

    public static var installComponents: [String] {
        ["/", "usr", "local", "libexec", "appshare", "pam_appshare.so"]
    }
}

public enum ApprovalKeyPolicy {
    public static let passcodeFallback = false
    public static let biometryCurrentSet = true
    public static let strongBoxRequired = true
    public static let biometricStrong = true
    public static let deviceCredentialAllowed = false
    public static let invalidatedByEnrollment = true
    public static let unlockedDeviceRequired = true
    public static let authTimeoutSeconds = 0
    public static let iosTagPrefix = "dev.appshare.ios.approval-key."
    public static let androidAliasPrefix = "dev.appshare.android.approval-key."
}

public enum ApprovalOutcome: String, Equatable {
    case approved, declined, timeout, noApprover, locked, error
}

public enum ApprovalDecision: Equatable {
    case allow
    case ignore(ApprovalOutcome)
}

public enum ApprovalReading: UInt8, Equatable {
    case unlocked = 0
    case screenLocked = 1
    case offConsole = 2
    case unestablished = 3
}

public struct ApprovalPosture: Equatable {
    public var reading: ApprovalReading
    public var ssh: Bool
    public var consoleUID: UInt32?
    public var requestUID: UInt32

    public init(reading: ApprovalReading, ssh: Bool, consoleUID: UInt32?, requestUID: UInt32) {
        self.reading = reading
        self.ssh = ssh
        self.consoleUID = consoleUID
        self.requestUID = requestUID
    }

    public var allows: Bool {
        reading == .unlocked && !ssh && consoleUID == requestUID
    }
}

public struct ApprovalFacts: Equatable {
    public var parsed: Bool
    public var purpose: UInt8
    public var serviceIsSudo: Bool
    public var issuedAt: UInt64
    public var expiresAt: UInt64
    public var now: UInt64
    public var nonceMatch: Bool
    public var signatureOK: Bool
    public var postureOK: Bool
    public var enrolled: Bool
    public var rateOK: Bool
    public var outstanding: Bool

    public init(parsed: Bool, purpose: UInt8, serviceIsSudo: Bool, issuedAt: UInt64, expiresAt: UInt64,
                now: UInt64, nonceMatch: Bool, signatureOK: Bool, postureOK: Bool, enrolled: Bool,
                rateOK: Bool, outstanding: Bool) {
        self.parsed = parsed
        self.purpose = purpose
        self.serviceIsSudo = serviceIsSudo
        self.issuedAt = issuedAt
        self.expiresAt = expiresAt
        self.now = now
        self.nonceMatch = nonceMatch
        self.signatureOK = signatureOK
        self.postureOK = postureOK
        self.enrolled = enrolled
        self.rateOK = rateOK
        self.outstanding = outstanding
    }
}

public enum ApprovalGate {
    /// Only a locally checked signature becomes an allow. Every other fact is ignore.
    public static func decide(_ facts: ApprovalFacts) -> ApprovalDecision {
        if !facts.postureOK { return .ignore(.locked) }
        if !facts.enrolled { return .ignore(.noApprover) }
        if !facts.parsed || facts.purpose != ApprovalPolicy.purposeSudo || !facts.serviceIsSudo {
            return .ignore(.error)
        }
        if facts.outstanding || !facts.rateOK { return .ignore(.error) }
        let windowOK = facts.expiresAt >= facts.issuedAt
            && facts.expiresAt - facts.issuedAt >= ApprovalPolicy.minTimeoutMs
            && facts.expiresAt - facts.issuedAt <= ApprovalPolicy.maxTimeoutMs
        if !windowOK { return .ignore(.error) }
        if facts.now < facts.issuedAt { return .ignore(.error) }
        if facts.now > facts.expiresAt { return .ignore(.timeout) }
        if !facts.nonceMatch || !facts.signatureOK { return .ignore(.error) }
        return .allow
    }
}

public struct ApprovalPathFact: Equatable {
    public enum Kind: UInt8 { case missing = 0, directory = 1, file = 2, symlink = 3 }
    public var uid: UInt32
    public var mode: UInt16
    public var kind: Kind
    public init(uid: UInt32, mode: UInt16, kind: Kind) {
        self.uid = uid
        self.mode = mode
        self.kind = kind
    }
}

public enum ApprovalPath {
    /// Every component from `/` through the module must be uid 0 and not group- or world-writable.
    public static func allows(_ facts: [ApprovalPathFact]) -> Bool {
        guard facts.count == ApprovalPolicy.installComponents.count else { return false }
        for (index, fact) in facts.enumerated() {
            if fact.uid != 0 || (fact.mode & 0o022) != 0 { return false }
            if fact.kind == .missing || fact.kind == .symlink { return false }
            if index < facts.count - 1 {
                if fact.kind != .directory { return false }
            } else if fact.kind != .file {
                return false
            }
        }
        return true
    }

    /// `lstat` of one path. A symlink is reported as a symlink and is not followed.
    public static func fact(at path: String) -> ApprovalPathFact {
        var info = stat()
        let rc = path.withCString { lstat($0, &info) }
        if rc != 0 {
            return ApprovalPathFact(uid: 0, mode: 0, kind: .missing)
        }
        let mode = UInt16(info.st_mode & 0o777)
        let uid = UInt32(info.st_uid)
        let kind: ApprovalPathFact.Kind
        switch info.st_mode & S_IFMT {
        case S_IFLNK: kind = .symlink
        case S_IFDIR: kind = .directory
        case S_IFREG: kind = .file
        default: kind = .missing
        }
        return ApprovalPathFact(uid: uid, mode: mode, kind: kind)
    }

    /// `root` stands in for `/`. The remaining names are `usr/local/libexec/appshare/pam_appshare.so`.
    public static func componentPaths(root: String) -> [String] {
        var paths: [String] = []
        var current = root
        for (index, part) in ApprovalPolicy.installComponents.enumerated() {
            if index == 0 {
                paths.append(current)
            } else {
                if current == "/" { current = "/" + part }
                else { current = current + "/" + part }
                paths.append(current)
            }
        }
        return paths
    }

    /// Live facts for a caller-supplied root. Tests pass a temp directory. This task does not pass `/`.
    public static func inspect(root: String) -> [ApprovalPathFact] {
        componentPaths(root: root).map { fact(at: $0) }
    }
}

public enum ApprovalSudoLocal {
    public static let begin = "# BEGIN AppShare"
    public static let endMark = "# END AppShare"
    public static var block: String {
        "\(begin)\n\(ApprovalPolicy.sudoLocalLine)\n\(endMark)\n"
    }

    public static func insert(_ text: String) -> String? {
        guard let range = region(text) else { return nil }
        if range.isEmpty {
            if text.isEmpty { return block }
            return text.hasSuffix("\n") ? text + block : text + "\n" + block
        }
        var out = text
        out.replaceSubrange(range, with: block)
        return out
    }

    public static func remove(_ text: String) -> String? {
        guard let range = region(text) else { return nil }
        if range.isEmpty { return text }
        var out = text
        out.replaceSubrange(range, with: "")
        return out
    }

    /// Writes only `path`. Refuses a path whose text is under a system prefix. Callers pass a temp file.
    public static func apply(to path: String, enable: Bool) -> Bool {
        if forbidden(path) { return false }
        let current = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        guard let next = enable ? insert(current) : remove(current) else { return false }
        do {
            try next.write(toFile: path, atomically: true, encoding: .utf8)
            return true
        } catch {
            return false
        }
    }

    public static func forbidden(_ path: String) -> Bool {
        let prefixes = ["/etc", "/private/etc", "/usr/local", "/Library", "/System", "/private/var/root"]
        let full = URL(fileURLWithPath: path).standardizedFileURL.path
        return prefixes.contains { full == $0 || full.hasPrefix($0 + "/") }
    }

    private static func region(_ text: String) -> Range<String.Index>? {
        let begins = occurrences(of: begin, in: text)
        let ends = occurrences(of: endMark, in: text)
        if begins.count > 1 || ends.count > 1 || begins.count != ends.count { return nil }
        guard let start = begins.first, let end = ends.first else {
            return text.startIndex..<text.startIndex
        }
        if end < start { return nil }
        var after = text.index(end, offsetBy: endMark.count)
        if after < text.endIndex && text[after] == "\n" { after = text.index(after: after) }
        return start..<after
    }

    private static func occurrences(of needle: String, in text: String) -> [String.Index] {
        var found: [String.Index] = []
        var from = text.startIndex
        while let range = text.range(of: needle, range: from..<text.endIndex) {
            found.append(range.lowerBound)
            from = range.upperBound
        }
        return found
    }
}

public enum ApprovalEscape {
    public static func escape(_ raw: Data) -> Data? {
        var out = Data()
        out.reserveCapacity(raw.count)
        for byte in raw {
            if byte == 0x5c {
                out.append(contentsOf: [0x5c, 0x5c])
            } else if byte < 0x20 || byte == 0x7f {
                let hex = Array("0123456789abcdef".utf8)
                out.append(0x5c)
                out.append(UInt8(ascii: "x"))
                out.append(hex[Int(byte >> 4)])
                out.append(hex[Int(byte & 0x0f)])
            } else {
                out.append(byte)
            }
            if out.count > ApprovalPolicy.maxTLV { return nil }
        }
        guard out.count <= ApprovalPolicy.maxTLV, unescape(out) == raw else { return nil }
        return out
    }

    public static func unescape(_ escaped: Data) -> Data? {
        if escaped.count > ApprovalPolicy.maxTLV { return nil }
        var out = Data()
        var index = 0
        let bytes = [UInt8](escaped)
        while index < bytes.count {
            let byte = bytes[index]
            if byte != 0x5c {
                out.append(byte)
                index += 1
                continue
            }
            if index + 1 >= bytes.count { return nil }
            let next = bytes[index + 1]
            if next == 0x5c {
                out.append(0x5c)
                index += 2
                continue
            }
            if next != UInt8(ascii: "x") || index + 3 >= bytes.count { return nil }
            guard let hi = hexValue(bytes[index + 2]), let lo = hexValue(bytes[index + 3]) else { return nil }
            let value = UInt8((hi << 4) | lo)
            if !(value < 0x20 || value == 0x7f) { return nil }
            out.append(value)
            index += 4
        }
        if out.count > ApprovalPolicy.maxTLV || !validUTF8(out) { return nil }
        return out
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): return byte - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): return byte - UInt8(ascii: "a") + 10
        default: return nil
        }
    }

    public static func validUTF8(_ data: Data) -> Bool {
        var index = 0
        let bytes = [UInt8](data)
        while index < bytes.count {
            let byte = bytes[index]
            let need: Int
            let min: UInt32
            let valueStart: UInt32
            if byte < 0x80 {
                index += 1
                continue
            } else if byte & 0xe0 == 0xc0 {
                need = 2
                min = 0x80
                valueStart = UInt32(byte & 0x1f)
            } else if byte & 0xf0 == 0xe0 {
                need = 3
                min = 0x800
                valueStart = UInt32(byte & 0x0f)
            } else if byte & 0xf8 == 0xf0 {
                need = 4
                min = 0x10000
                valueStart = UInt32(byte & 0x07)
            } else {
                return false
            }
            if index + need > bytes.count { return false }
            var point = valueStart
            for step in 1..<need {
                let cont = bytes[index + step]
                if cont & 0xc0 != 0x80 { return false }
                point = (point << 6) | UInt32(cont & 0x3f)
            }
            if point < min || point > 0x10ffff || (point >= 0xd800 && point <= 0xdfff) { return false }
            index += need
        }
        return true
    }
}

public struct ApproveChallenge: Equatable {
    public var purpose: UInt8
    public var macFingerprint: Data
    public var devicePin: Data
    public var approvalFingerprint: Data
    public var nonce: Data
    public var issuedAt: UInt64
    public var expiresAt: UInt64
    public var uid: UInt32
    public var pid: UInt32
    public var service: String
    public var user: String
    public var targetUser: String
    public var tty: String
    public var command: String
    public var requestedBy: [String]

    public init(purpose: UInt8, macFingerprint: Data, devicePin: Data, approvalFingerprint: Data, nonce: Data,
                issuedAt: UInt64, expiresAt: UInt64, uid: UInt32, pid: UInt32, service: String, user: String,
                targetUser: String, tty: String, command: String, requestedBy: [String]) {
        self.purpose = purpose
        self.macFingerprint = macFingerprint
        self.devicePin = devicePin
        self.approvalFingerprint = approvalFingerprint
        self.nonce = nonce
        self.issuedAt = issuedAt
        self.expiresAt = expiresAt
        self.uid = uid
        self.pid = pid
        self.service = service
        self.user = user
        self.targetUser = targetUser
        self.tty = tty
        self.command = command
        self.requestedBy = requestedBy
    }
}

public struct EnrollChallenge: Equatable {
    public var macFingerprint: Data
    public var devicePin: Data
    public var nonce: Data
    public var issuedAt: UInt64
    public var expiresAt: UInt64
}

public enum ApprovalOp: UInt8 {
    case request = 1
    case approve = 2
    case decline = 3
    case cancel = 4
    case enrollBegin = 5
    case enrollKey = 6
}

public struct ApprovalFrame: Equatable {
    public var op: ApprovalOp
    public var requestID: Data
    public var body: Data
}

public struct EnrollKeyBody: Equatable {
    public var spki: Data
    public var signature: Data
    public var attestation: Data
}

enum ApprovalBytes {
    static func u16(_ value: UInt16) -> Data { Data([UInt8(value >> 8), UInt8(value & 0xff)]) }
    static func u32(_ value: UInt32) -> Data {
        Data([UInt8(value >> 24), UInt8((value >> 16) & 0xff), UInt8((value >> 8) & 0xff), UInt8(value & 0xff)])
    }
    static func u64(_ value: UInt64) -> Data {
        var out = Data()
        for shift in stride(from: 56, through: 0, by: -8) { out.append(UInt8((value >> shift) & 0xff)) }
        return out
    }
    static func readU16(_ data: Data, _ offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= data.count else { return nil }
        return (UInt16(data[data.index(data.startIndex, offsetBy: offset)]) << 8)
            | UInt16(data[data.index(data.startIndex, offsetBy: offset + 1)])
    }
    static func readU32(_ data: Data, _ offset: Int) -> UInt32? {
        guard let high = readU16(data, offset), let low = readU16(data, offset + 2) else { return nil }
        return (UInt32(high) << 16) | UInt32(low)
    }
    static func readU64(_ data: Data, _ offset: Int) -> UInt64? {
        guard let high = readU32(data, offset), let low = readU32(data, offset + 4) else { return nil }
        return (UInt64(high) << 32) | UInt64(low)
    }
    static func slice(_ data: Data, _ offset: Int, _ count: Int) -> Data? {
        guard offset >= 0, count >= 0, offset + count <= data.count else { return nil }
        let start = data.index(data.startIndex, offsetBy: offset)
        return data.subdata(in: start..<data.index(start, offsetBy: count))
    }
}

public enum ApprovalCodec {
    public static func encodeApprove(_ challenge: ApproveChallenge) -> Data? {
        guard challenge.macFingerprint.count == 32, challenge.devicePin.count == 32,
              challenge.approvalFingerprint.count == 32, challenge.nonce.count == 32,
              challenge.purpose == ApprovalPolicy.purposeSudo || challenge.purpose == ApprovalPolicy.purposeRight,
              challenge.requestedBy.count <= ApprovalPolicy.maxRequestedBy,
              let service = field(1, challenge.service),
              let user = field(2, challenge.user),
              let target = field(3, challenge.targetUser),
              let tty = field(4, challenge.tty),
              let command = field(5, challenge.command) else { return nil }
        var out = Data()
        out.append(ApprovalPolicy.approveDomain)
        out.append(challenge.purpose)
        out.append(challenge.macFingerprint)
        out.append(challenge.devicePin)
        out.append(challenge.approvalFingerprint)
        out.append(challenge.nonce)
        out.append(ApprovalBytes.u64(challenge.issuedAt))
        out.append(ApprovalBytes.u64(challenge.expiresAt))
        out.append(ApprovalBytes.u32(challenge.uid))
        out.append(ApprovalBytes.u32(challenge.pid))
        out.append(service)
        out.append(user)
        out.append(target)
        out.append(tty)
        out.append(command)
        for name in challenge.requestedBy {
            guard let item = field(6, name) else { return nil }
            out.append(item)
        }
        if out.count > ApprovalPolicy.maxChallenge { return nil }
        return out
    }

    public static func parseApprove(_ data: Data) -> ApproveChallenge? {
        if data.count < ApprovalPolicy.headerLength || data.count > ApprovalPolicy.maxChallenge { return nil }
        guard data.prefix(ApprovalPolicy.approveDomain.count) == ApprovalPolicy.approveDomain else { return nil }
        let purpose = data[data.index(data.startIndex, offsetBy: 20)]
        guard purpose == ApprovalPolicy.purposeSudo || purpose == ApprovalPolicy.purposeRight else { return nil }
        guard let mac = ApprovalBytes.slice(data, 21, 32),
              let pin = ApprovalBytes.slice(data, 53, 32),
              let approval = ApprovalBytes.slice(data, 85, 32),
              let nonce = ApprovalBytes.slice(data, 117, 32),
              let issued = ApprovalBytes.readU64(data, 149),
              let expires = ApprovalBytes.readU64(data, 157),
              let uid = ApprovalBytes.readU32(data, 165),
              let pid = ApprovalBytes.readU32(data, 169) else { return nil }
        var fields = [UInt8: [String]]()
        var offset = ApprovalPolicy.headerLength
        var seen = [Int](repeating: 0, count: 7)
        while offset < data.count {
            if offset + 3 > data.count { return nil }
            let type = Int(data[data.index(data.startIndex, offsetBy: offset)])
            guard let length = ApprovalBytes.readU16(data, offset + 1) else { return nil }
            if type < 1 || type > 6 || Int(length) > ApprovalPolicy.maxTLV { return nil }
            let start = offset + 3
            if start + Int(length) > data.count { return nil }
            guard let raw = ApprovalBytes.slice(data, start, Int(length)),
                  let plain = ApprovalEscape.unescape(raw),
                  let text = String(data: plain, encoding: .utf8) else { return nil }
            seen[type] += 1
            if type < 6 && seen[type] != 1 { return nil }
            if type == 6 && seen[6] > ApprovalPolicy.maxRequestedBy { return nil }
            fields[UInt8(type), default: []].append(text)
            offset = start + Int(length)
        }
        if offset != data.count { return nil }
        for type in 1...5 where seen[type] != 1 { return nil }
        guard let service = fields[1]?.first, let user = fields[2]?.first, let target = fields[3]?.first,
              let tty = fields[4]?.first, let command = fields[5]?.first else { return nil }
        if purpose == ApprovalPolicy.purposeSudo && service != "sudo" { return nil }
        return ApproveChallenge(purpose: purpose, macFingerprint: mac, devicePin: pin, approvalFingerprint: approval,
                                nonce: nonce, issuedAt: issued, expiresAt: expires, uid: uid, pid: pid,
                                service: service, user: user, targetUser: target, tty: tty, command: command,
                                requestedBy: fields[6] ?? [])
    }

    public static func encodeEnroll(_ challenge: EnrollChallenge) -> Data? {
        guard challenge.macFingerprint.count == 32, challenge.devicePin.count == 32, challenge.nonce.count == 32 else { return nil }
        var out = Data()
        out.append(ApprovalPolicy.enrollDomain)
        out.append(challenge.macFingerprint)
        out.append(challenge.devicePin)
        out.append(challenge.nonce)
        out.append(ApprovalBytes.u64(challenge.issuedAt))
        out.append(ApprovalBytes.u64(challenge.expiresAt))
        return out.count == ApprovalPolicy.enrollLength ? out : nil
    }

    public static func parseEnroll(_ data: Data) -> EnrollChallenge? {
        guard data.count == ApprovalPolicy.enrollLength,
              data.prefix(ApprovalPolicy.enrollDomain.count) == ApprovalPolicy.enrollDomain,
              let mac = ApprovalBytes.slice(data, 19, 32),
              let pin = ApprovalBytes.slice(data, 51, 32),
              let nonce = ApprovalBytes.slice(data, 83, 32),
              let issued = ApprovalBytes.readU64(data, 115),
              let expires = ApprovalBytes.readU64(data, 123) else { return nil }
        return EnrollChallenge(macFingerprint: mac, devicePin: pin, nonce: nonce, issuedAt: issued, expiresAt: expires)
    }

    public static func encodeFrame(op: ApprovalOp, requestID: Data, body: Data) -> Data? {
        guard requestID.count == 8, 9 + body.count <= ApprovalPolicy.maxFrame else { return nil }
        if op == .approve && (body.isEmpty || body.count > ApprovalPolicy.signatureMax) { return nil }
        if op == .decline || op == .cancel, !body.isEmpty { return nil }
        var out = Data([op.rawValue])
        out.append(requestID)
        out.append(body)
        return out
    }

    public static func parseFrame(_ data: Data) -> ApprovalFrame? {
        guard data.count >= 9, data.count <= ApprovalPolicy.maxFrame,
              let op = ApprovalOp(rawValue: data[data.startIndex]) else { return nil }
        let requestID = data.subdata(in: data.index(data.startIndex, offsetBy: 1)..<data.index(data.startIndex, offsetBy: 9))
        let body = data.subdata(in: data.index(data.startIndex, offsetBy: 9)..<data.endIndex)
        if op == .approve && (body.isEmpty || body.count > ApprovalPolicy.signatureMax) { return nil }
        if (op == .decline || op == .cancel) && !body.isEmpty { return nil }
        if op == .request && parseApprove(body) == nil { return nil }
        if op == .enrollBegin && parseEnroll(body) == nil { return nil }
        if op == .enrollKey && parseEnrollKey(body) == nil { return nil }
        return ApprovalFrame(op: op, requestID: requestID, body: body)
    }

    public static func encodeEnrollKey(spki: Data, signature: Data, attestation: Data) -> Data? {
        guard spki.count == ApprovalPolicy.spkiLength, (1...ApprovalPolicy.signatureMax).contains(signature.count),
              attestation.count <= ApprovalPolicy.attestationMax else { return nil }
        var out = ApprovalBytes.u16(UInt16(spki.count))
        out.append(spki)
        out.append(ApprovalBytes.u16(UInt16(signature.count)))
        out.append(signature)
        out.append(ApprovalBytes.u32(UInt32(attestation.count)))
        out.append(attestation)
        return out
    }

    public static func parseEnrollKey(_ data: Data) -> EnrollKeyBody? {
        guard let spkiLen = ApprovalBytes.readU16(data, 0), Int(spkiLen) == ApprovalPolicy.spkiLength,
              let spki = ApprovalBytes.slice(data, 2, Int(spkiLen)) else { return nil }
        let sigAt = 2 + Int(spkiLen)
        guard let sigLen = ApprovalBytes.readU16(data, sigAt), (1...ApprovalPolicy.signatureMax).contains(Int(sigLen)),
              let signature = ApprovalBytes.slice(data, sigAt + 2, Int(sigLen)) else { return nil }
        let attAt = sigAt + 2 + Int(sigLen)
        guard let attLen = ApprovalBytes.readU32(data, attAt), Int(attLen) <= ApprovalPolicy.attestationMax,
              let attestation = ApprovalBytes.slice(data, attAt + 4, Int(attLen)),
              attAt + 4 + Int(attLen) == data.count else { return nil }
        return EnrollKeyBody(spki: spki, signature: signature, attestation: attestation)
    }

    private static func field(_ type: UInt8, _ text: String) -> Data? {
        guard let escaped = ApprovalEscape.escape(Data(text.utf8)) else { return nil }
        var out = Data([type])
        out.append(ApprovalBytes.u16(UInt16(escaped.count)))
        out.append(escaped)
        return out
    }
}

/// Builds the sudo_local block only after the module path passes the live walk. Callers pass temp paths.
public enum ApprovalEnable {
    public static func prepare(moduleRoot: String, sudoLocal: String, enable: Bool) -> Bool {
        if ApprovalSudoLocal.forbidden(moduleRoot) || ApprovalSudoLocal.forbidden(sudoLocal) { return false }
        let facts = ApprovalPath.inspect(root: moduleRoot)
        if !ApprovalPath.allows(facts) { return false }
        return ApprovalSudoLocal.apply(to: sudoLocal, enable: enable)
    }
}

public enum ApprovalCompare {
    public static func code(challenge: Data, spki: Data) -> String {
        var material = challenge
        material.append(spki)
        let digest = Array(SHA256.hash(data: material))
        var value = 0
        for byte in digest { value = (value * 256 + Int(byte)) % 1_000_000 }
        return String(format: "%06d", value)
    }
}

public struct ApprovalNonceMemory {
    private var seen: [Data] = []
    public init() {}
    public mutating func accept(_ nonce: Data) -> Bool {
        guard nonce.count == 32 else { return false }
        if seen.contains(nonce) { return false }
        seen.append(nonce)
        if seen.count > 64 { seen.removeFirst(seen.count - 64) }
        return true
    }
}

public enum ApprovalPhone {
    public static func maySign(issuedAt: UInt64, expiresAt: UInt64, now: UInt64, nonce: Data,
                               memory: inout ApprovalNonceMemory) -> Bool {
        if now > expiresAt &+ ApprovalPolicy.skewMs { return false }
        if issuedAt > now &+ ApprovalPolicy.skewMs { return false }
        return memory.accept(nonce)
    }
}

public struct ApprovalRateLimit {
    public private(set) var stamps: [UInt64] = []
    public init() {}
    public mutating func allow(now: UInt64) -> Bool {
        stamps = stamps.filter { now >= $0 && now - $0 < 60_000 }
        if stamps.count >= ApprovalPolicy.ratePerMinute { return false }
        stamps.append(now)
        return true
    }
}

public struct ApprovalRecord: Equatable {
    /// The directory the PAM module reads. Writers refuse it. Tests use a temp directory.
    public static let liveApproverDirectory = "/Library/Application Support/AppShare/Approvers"

    public var uid: UInt32
    public var macFingerprint: Data
    public var devicePin: Data
    public var approvalSPKI: Data
    public var platform: String
    public var protection: String
    public var enrolledAt: UInt64
    public var displayName: String

    public init(uid: UInt32, macFingerprint: Data, devicePin: Data, approvalSPKI: Data, platform: String,
                protection: String, enrolledAt: UInt64, displayName: String) {
        self.uid = uid
        self.macFingerprint = macFingerprint
        self.devicePin = devicePin
        self.approvalSPKI = approvalSPKI
        self.platform = platform
        self.protection = protection
        self.enrolledAt = enrolledAt
        self.displayName = displayName
    }

    public var paired: Bool {
        (platform == "ios" && protection == "secureEnclave") || (platform == "android" && protection == "strongBox")
    }

    public func xml() -> String? {
        guard paired, macFingerprint.count == 32, devicePin.count == 32,
              approvalSPKI.count == ApprovalPolicy.spkiLength,
              let name = ApprovalRecord.xmlText(displayName) else { return nil }
        let lines = [
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>",
            "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">",
            "<plist version=\"1.0\">",
            "<dict>",
            "<key>approvalSPKI</key>",
            "<data>\(approvalSPKI.base64EncodedString())</data>",
            "<key>devicePin</key>",
            "<data>\(devicePin.base64EncodedString())</data>",
            "<key>displayName</key>",
            "<string>\(name)</string>",
            "<key>enrolledAt</key>",
            "<integer>\(enrolledAt)</integer>",
            "<key>macFingerprint</key>",
            "<data>\(macFingerprint.base64EncodedString())</data>",
            "<key>platform</key>",
            "<string>\(platform)</string>",
            "<key>protection</key>",
            "<string>\(protection)</string>",
            "<key>uid</key>",
            "<integer>\(uid)</integer>",
            "<key>version</key>",
            "<integer>1</integer>",
            "</dict>",
            "</plist>",
            "",
        ]
        return lines.joined(separator: "\n")
    }

    public static func parse(_ xml: String) -> ApprovalRecord? {
        guard let spki = data(xml, "approvalSPKI"), let pin = data(xml, "devicePin"),
              let name = text(xml, "displayName"), let enrolled = integer(xml, "enrolledAt"),
              let mac = data(xml, "macFingerprint"), let platform = text(xml, "platform"),
              let protection = text(xml, "protection"), let uid = integer(xml, "uid"),
              uid <= UInt64(UInt32.max), integer(xml, "version") == 1 else { return nil }
        let record = ApprovalRecord(uid: UInt32(uid), macFingerprint: mac, devicePin: pin, approvalSPKI: spki,
                                    platform: platform, protection: protection, enrolledAt: enrolled, displayName: name)
        guard record.paired, record.xml() == xml else { return nil }
        return record
    }

    /// Writes `<uid>.plist` under `directory` and reads it back. A forbidden path, including the live approver directory, is refused.
    public func write(toDirectory directory: String) -> Bool {
        if directory == Self.liveApproverDirectory || directory.hasPrefix(Self.liveApproverDirectory + "/") { return false }
        if ApprovalSudoLocal.forbidden(directory) { return false }
        let file = URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent("\(uid).plist")
        if ApprovalSudoLocal.forbidden(file.path) { return false }
        guard let body = xml() else { return false }
        do {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            try body.write(to: file, atomically: true, encoding: .utf8)
            let read = try String(contentsOf: file, encoding: .utf8)
            guard ApprovalRecord.parse(read) == self else {
                try? FileManager.default.removeItem(at: file)
                return false
            }
            return true
        } catch {
            return false
        }
    }

    private static func xmlText(_ name: String) -> String? {
        let bytes = Data(name.utf8)
        if name.isEmpty || bytes.count > 64 || bytes.contains(where: { $0 < 0x20 || $0 == 0x7f }) { return nil }
        return name.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func data(_ xml: String, _ key: String) -> Data? {
        guard let raw = element(xml, key, "data"), let data = Data(base64Encoded: raw), !raw.contains("\n") else { return nil }
        return data
    }

    private static func text(_ xml: String, _ key: String) -> String? {
        guard let raw = element(xml, key, "string") else { return nil }
        let name = raw.replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&amp;", with: "&")
        return xmlText(name) == raw ? name : nil
    }

    private static func integer(_ xml: String, _ key: String) -> UInt64? {
        guard let raw = element(xml, key, "integer"), let value = UInt64(raw) else { return nil }
        return String(value) == raw ? value : nil
    }

    private static func element(_ xml: String, _ key: String, _ tag: String) -> String? {
        let needle = "<key>\(key)</key>\n<\(tag)>"
        guard let start = xml.range(of: needle) else { return nil }
        let rest = xml[start.upperBound...]
        guard let end = rest.range(of: "</\(tag)>") else { return nil }
        return String(rest[..<end.lowerBound])
    }
}

/// Persists one approver record. The live `/Library` directory is refused. Callers pass a temp directory.
public enum ApprovalEnrollment {
    public static func persist(_ record: ApprovalRecord, directory: String) -> Bool {
        if directory == ApprovalRecord.liveApproverDirectory || directory.hasPrefix(ApprovalRecord.liveApproverDirectory + "/") {
            return false
        }
        if ApprovalSudoLocal.forbidden(directory) { return false }
        return record.write(toDirectory: directory)
    }
}

public enum ApprovalLog {
    private static let log = OSLog(subsystem: "dev.appshare.mac", category: "approval")

    public static func sanitizeDevice(_ name: String) -> String {
        let bytes = [UInt8](name.utf8)
        if bytes.isEmpty || bytes.count > 32 { return "-" }
        let allowed = { (byte: UInt8) -> Bool in
            (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z"))
                || (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z"))
                || (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
                || byte == UInt8(ascii: " ") || byte == UInt8(ascii: ".") || byte == UInt8(ascii: "_")
                || byte == UInt8(ascii: "-")
        }
        return bytes.allSatisfy(allowed) ? name : "-"
    }

    /// The line carries the request id, purpose, outcome, device short name, and duration. Nothing else.
    public static func line(id: Data, purpose: String, outcome: ApprovalOutcome, device: String, durationMs: UInt64) -> String? {
        guard id.count == 8, purpose == "sudo" || purpose == "enroll" else { return nil }
        let hex = id.map { String(format: "%02x", $0) }.joined()
        return "approval id=\(hex) purpose=\(purpose) outcome=\(outcome.rawValue) device=\(sanitizeDevice(device)) durationMs=\(durationMs)"
    }

    public static func write(_ line: String) {
        os_log("%{private}s", log: log, type: .default, line)
    }
}

/// One outstanding sudo request and the per-minute cap. Lives in the long-lived daemon, not in sudo.
public final class ApprovalBroker {
    private var rate = ApprovalRateLimit()
    private var id: Data?
    private var ready: Int?
    private var signature = Data()
    private let lock = NSLock()
    private var waiter: DispatchSemaphore?

    public init() {}

    /// Status 2 only when a host is connected. No host is 1. A second request or a bad frame is 0.
    public func submit(frame: Data, hosts: Int, now: UInt64) -> Int {
        lock.lock()
        defer { lock.unlock() }
        guard let parsed = ApprovalCodec.parseFrame(frame), parsed.op == .request else { return 0 }
        if id != nil { return 0 }
        if !rate.allow(now: now) { return 0 }
        if hosts <= 0 { return 1 }
        id = parsed.requestID
        ready = nil
        signature.removeAll(keepingCapacity: false)
        return 2
    }

    /// Waits up to `waitMs` for the phone. A missing request is 0. A quiet phone is 4.
    public func collect(id request: Data, waitMs: Int) -> (status: Int, signature: Data) {
        lock.lock()
        guard id == request else { lock.unlock(); return (0, Data()) }
        if let ready {
            let sig = signature
            clear()
            lock.unlock()
            return (ready, sig)
        }
        let sem = DispatchSemaphore(value: 0)
        waiter = sem
        lock.unlock()
        _ = sem.wait(timeout: .now() + .milliseconds(waitMs))
        lock.lock()
        let status = ready ?? 4
        let sig = ready == 5 ? signature : Data()
        clear()
        waiter = nil
        lock.unlock()
        return (status, sig)
    }

    /// An approve or decline for the outstanding id. Anything else leaves the waiter running.
    public func phone(_ frame: Data) {
        lock.lock()
        defer { lock.unlock() }
        guard let parsed = ApprovalCodec.parseFrame(frame), parsed.requestID == id else { return }
        if parsed.op == .approve {
            ready = 5
            signature = parsed.body
        } else if parsed.op == .decline {
            ready = 3
            signature.removeAll(keepingCapacity: false)
        } else {
            return
        }
        waiter?.signal()
    }

    private func clear() {
        id = nil
        ready = nil
        signature.removeAll(keepingCapacity: false)
    }
}

public enum ApprovalCrypto {
    public static func fingerprint(_ spki: Data) -> Data {
        Data(SHA256.hash(data: spki))
    }

    public static func verify(spki: Data, message: Data, signature: Data) -> Bool {
        guard spki.count == ApprovalPolicy.spkiLength, spki.prefix(ApprovalPolicy.p256Prefix.count) == ApprovalPolicy.p256Prefix,
              (1...ApprovalPolicy.signatureMax).contains(signature.count) else { return false }
        do {
            let key = try P256.Signing.PublicKey(derRepresentation: spki)
            let sig = try P256.Signing.ECDSASignature(derRepresentation: signature)
            return key.isValidSignature(sig, for: message)
        } catch {
            return false
        }
    }
}
