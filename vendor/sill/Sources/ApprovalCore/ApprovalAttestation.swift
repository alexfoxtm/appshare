import Foundation
import Security

/// Android key attestation, fail closed. The package signing digest is not pinned in this tree,
/// so Android enrollment stays rejected until a digest is passed in. iOS has no third-party
/// Secure Enclave attestation; an empty chain is accepted only for the ios platform by the caller.
public struct ApprovalAuthorization: Equatable {
    public var securityLevel: Int
    public var fingerprintOnly: Bool
    public var perUse: Bool
    public var unlockedDeviceRequired: Bool
    public var noAuthRequired: Bool
    public var packageName: String?
    public var digest: Data?
}

public enum ChainTrust: String {
    case trusted
    case rootAbsent
    case malformed
    case untrusted
}

public enum ApprovalAttestation {
    public static let packageName = "dev.appshare.android"
    /// Debug application id from `applicationIdSuffix = ".debug"`.
    public static let debugPackageName = "dev.appshare.android.debug"
    /// Nil until AppShare's release signing-cert digest is pinned. Do not invent one.
    public static let productionDigest: Data? = nil
    /// Nil until a Google hardware attestation root is pinned. A nil root is `rootAbsent`, not trusted.
    private static var pinnedHardwareRoot: Data?
    public static var googleHardwareRoot: Data? { pinnedHardwareRoot }

    public static func acceptsPackage(_ name: String?) -> Bool {
        name == packageName || name == debugPackageName
    }

    /// Galaxy may advertise approval only when a digest and a Google root are both pinned.
    public static func canAdvertise() -> Bool {
        productionDigest != nil && googleHardwareRoot != nil
    }

    public static func androidMayEnroll(_ auth: ApprovalAuthorization, expectedDigest: Data?) -> Bool {
        guard let expectedDigest, expectedDigest.count == 32, auth.digest == expectedDigest else { return false }
        return auth.securityLevel == 2 && auth.fingerprintOnly && auth.perUse && auth.unlockedDeviceRequired
            && !auth.noAuthRequired && acceptsPackage(auth.packageName)
    }

    /// True only for a chain that verifies to the pinned Google root. An absent root is not trusted.
    public static func chainTrusted(_ certificates: [Data]) -> Bool {
        chainResult(certificates) == .trusted
    }

    public static func chainResult(_ certificates: [Data]) -> ChainTrust {
        if certificates.isEmpty || certificates.count > 8 { return .malformed }
        for certificate in certificates {
            if certificate.isEmpty || certificate.count > 8192 || certificate.first != 0x30 { return .malformed }
            var cursor = DerCursor(certificate)
            guard cursor.take(tag: 0x30) != nil, cursor.finished else { return .malformed }
        }
        guard let root = pinnedRoot() else { return .rootAbsent }
        return verifyChain(certificates, root: root) ? .trusted : .untrusted
    }

    private static func pinnedRoot() -> Data? { googleHardwareRoot }

    /// Verifies the leaf-to-root path with SecTrust. The caller passes a non-nil root.
    private static func verifyChain(_ certificates: [Data], root: Data) -> Bool {
        let certs = certificates.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }
        guard certs.count == certificates.count, let anchor = SecCertificateCreateWithData(nil, root as CFData) else { return false }
        var trust: SecTrust?
        let policy = SecPolicyCreateBasicX509()
        guard SecTrustCreateWithCertificates(certs as CFArray, policy, &trust) == errSecSuccess, let trust else { return false }
        SecTrustSetAnchorCertificates(trust, [anchor] as CFArray)
        SecTrustSetAnchorCertificatesOnly(trust, true)
        var error: CFError?
        return SecTrustEvaluateWithError(trust, &error)
    }

    public static func parseKeyDescription(_ der: Data) -> ApprovalAuthorization? {
        var cursor = DerCursor(der)
        guard let body = cursor.take(tag: 0x30), cursor.finished else { return nil }
        var fields = DerCursor(body)
        guard let _ = fields.integer(), let level = fields.enumerated(),
              let _ = fields.integer(), let _ = fields.enumerated(),
              let _ = fields.take(tag: 0x04), let _ = fields.take(tag: 0x04),
              let _ = fields.take(tag: 0x30), let tee = fields.take(tag: 0x30), fields.finished else { return nil }
        var auth = ApprovalAuthorization(securityLevel: level, fingerprintOnly: false, perUse: true,
                                         unlockedDeviceRequired: false, noAuthRequired: false,
                                         packageName: nil, digest: nil)
        var teeCursor = DerCursor(tee)
        while !teeCursor.finished {
            guard let item = teeCursor.explicit() else { return nil }
            switch item.number {
            case 503:
                auth.noAuthRequired = true
            case 504:
                var inner = DerCursor(item.body)
                guard let value = inner.integer(), inner.finished else { return nil }
                auth.fingerprintOnly = value == 2
            case 505:
                var inner = DerCursor(item.body)
                guard let value = inner.integer(), inner.finished else { return nil }
                auth.perUse = value == 0
            case 509:
                auth.unlockedDeviceRequired = item.body == Data([0x05, 0x00])
            case 709:
                var inner = DerCursor(item.body)
                guard let octets = inner.take(tag: 0x04), inner.finished,
                      let parsed = package(octets) else { return nil }
                auth.packageName = parsed.name
                auth.digest = parsed.digest
            default:
                break
            }
        }
        return auth
    }

    public static func keyDescription(challenge: Data, digest: Data) -> Data? {
        guard digest.count == 32, challenge.count <= 128 else { return nil }
        let packageInfo = der(0x30, der(0x04, Data(packageName.utf8)) + der(0x31, der(0x04, digest)))
        let applicationID = der(0x30, der(0x31, packageInfo))
        let tee = explicit(504, der(0x02, Data([0x02])))
            + explicit(509, Data([0x05, 0x00]))
            + explicit(709, der(0x04, applicationID))
        let body = der(0x02, Data([0x04])) + der(0x0a, Data([0x02])) + der(0x02, Data([0x01]))
            + der(0x0a, Data([0x02])) + der(0x04, challenge) + der(0x04, Data()) + der(0x30, Data())
            + der(0x30, tee)
        return der(0x30, body)
    }

    private static func package(_ derData: Data) -> (name: String, digest: Data)? {
        var root = DerCursor(derData)
        guard let wrapped = root.take(tag: 0x30), root.finished else { return nil }
        var wrappedCursor = DerCursor(wrapped)
        guard let set = wrappedCursor.take(tag: 0x31), wrappedCursor.finished else { return nil }
        var setCursor = DerCursor(set)
        guard let info = setCursor.take(tag: 0x30), setCursor.finished else { return nil }
        var infoCursor = DerCursor(info)
        guard let nameBytes = infoCursor.take(tag: 0x04), let digests = infoCursor.take(tag: 0x31),
              infoCursor.finished, let name = String(data: nameBytes, encoding: .utf8) else { return nil }
        var digestCursor = DerCursor(digests)
        guard let digest = digestCursor.take(tag: 0x04), digestCursor.finished, digest.count == 32 else { return nil }
        return (name, digest)
    }

    private static func der(_ tag: UInt8, _ body: Data) -> Data {
        var out = Data([tag])
        out.append(length(body.count))
        out.append(body)
        return out
    }

    private static func length(_ count: Int) -> Data {
        if count < 0x80 { return Data([UInt8(count)]) }
        if count < 0x100 { return Data([0x81, UInt8(count)]) }
        return Data([0x82, UInt8(count >> 8), UInt8(count & 0xff)])
    }

    private static func explicit(_ number: Int, _ inner: Data) -> Data {
        var out = Data([0xbf])
        var value = number
        var parts: [UInt8] = [UInt8(value & 0x7f)]
        value >>= 7
        while value > 0 {
            parts.append(UInt8((value & 0x7f) | 0x80))
            value >>= 7
        }
        out.append(contentsOf: parts.reversed())
        out.append(length(inner.count))
        out.append(inner)
        return out
    }
}

private struct DerCursor {
    var data: Data
    var index = 0
    var finished: Bool { index == data.count }
    init(_ data: Data) { self.data = data }

    mutating func take(tag expected: UInt8) -> Data? {
        guard index < data.count, data[data.index(data.startIndex, offsetBy: index)] == expected else { return nil }
        index += 1
        guard let count = readLength(), let body = slice(count) else { return nil }
        return body
    }

    mutating func integer() -> Int? {
        guard let body = take(tag: 0x02), (1...4).contains(body.count) else { return nil }
        return magnitude(body)
    }

    mutating func enumerated() -> Int? {
        guard let body = take(tag: 0x0a), (1...4).contains(body.count) else { return nil }
        return magnitude(body)
    }

    mutating func explicit() -> (number: Int, body: Data)? {
        guard index < data.count else { return nil }
        let start = data.index(data.startIndex, offsetBy: index)
        let first = data[start]
        guard first & 0xe0 == 0xa0 else { return nil }
        index += 1
        var number = Int(first & 0x1f)
        if number == 0x1f {
            number = 0
            var guardBits = 0
            while true {
                guard index < data.count, guardBits < 4 else { return nil }
                let byte = data[data.index(data.startIndex, offsetBy: index)]
                index += 1
                number = (number << 7) | Int(byte & 0x7f)
                guardBits += 1
                if byte & 0x80 == 0 { break }
            }
        }
        guard let count = readLength(), let body = slice(count) else { return nil }
        return (number, body)
    }

    private mutating func readLength() -> Int? {
        guard index < data.count else { return nil }
        let byte = data[data.index(data.startIndex, offsetBy: index)]
        index += 1
        if byte < 0x80 { return Int(byte) }
        let octets = Int(byte & 0x7f)
        if byte & 0x80 == 0 || octets == 0 || octets > 2 || index + octets > data.count { return nil }
        var count = 0
        for _ in 0..<octets {
            count = (count << 8) | Int(data[data.index(data.startIndex, offsetBy: index)])
            index += 1
        }
        return count
    }

    private mutating func slice(_ count: Int) -> Data? {
        guard count >= 0, index + count <= data.count else { return nil }
        let start = data.index(data.startIndex, offsetBy: index)
        index += count
        return data.subdata(in: start..<data.index(start, offsetBy: count))
    }

    private func magnitude(_ body: Data) -> Int? {
        if body.count > 1 && body.first == 0x00 && (body.dropFirst().first ?? 0) < 0x80 { return nil }
        var value = 0
        for byte in body {
            if byte & 0x80 != 0 && value == 0 && body.count > 1 && body.first != 0x00 && byte == body.first {
                return nil
            }
            value = (value << 8) | Int(byte)
        }
        return value
    }
}
