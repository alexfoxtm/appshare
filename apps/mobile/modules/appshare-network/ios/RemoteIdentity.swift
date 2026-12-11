import CryptoKit
import Foundation
import Security

// Ported from AppShare's Apache-2.0 sources at 612a9efd5acbb0de3a5f366f1fd5fa4bd4728e02:
//   vendor/sill/Sources/StreamProtocol/RemoteIdentity.swift
//   (Base64URL, SPKI, MacID, SelfSignedCertificate, RemoteIdentity, RemoteKey, DER)
//   vendor/sill/iOSClient/SavedMacs.swift (`DeviceKeyPolicy`)
// See this module's README for the notice.
//
// Identities for the remote door: one P-256 key per install. Trust is the key
// itself, pinned as the SHA-256 of its SubjectPublicKeyInfo. The device and
// the host each present a certificate built from the stored key; the TLS
// verify block checks only the pin (never names, dates or chains).
//
// Pure except for Security/CryptoKit. No Expo import, so the simulator-SDK
// typecheck covers this file.

/// base64url without padding (RFC 4648 section 5): every byte string in the
/// pairing link, kind 19 and kind 20.
enum Base64URL {
    static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Nil for anything that is not canonical unpadded base64url (padding, the
    /// standard alphabet's + and /, whitespace, a length no encoding produces).
    static func decode(_ text: String) -> Data? {
        guard text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }),
              text.count % 4 != 1 else { return nil }
        var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        s += String(repeating: "=", count: (4 - s.count % 4) % 4)
        guard let d = Data(base64Encoded: s), encode(d) == text else { return nil }
        return d
    }
}

/// The SubjectPublicKeyInfo of a P-256 key and its SHA-256, the fingerprint
/// every pin compares.
enum SPKI {
    /// `SEQUENCE { SEQUENCE { OID 1.2.840.10045.2.1, OID 1.2.840.10045.3.1.7 },
    /// BIT STRING (0x00 || point) }` for a 65-byte uncompressed point.
    static func der(point: Data) -> Data {
        Data(DER.sequence([DER.sequence([DER.oid(DER.ecPublicKey), DER.oid(DER.prime256v1)]),
                           DER.bitString([UInt8](point))]))
    }

    /// SHA-256 of `der(point:)`: 32 bytes; 43 characters as base64url.
    static func fingerprint(point: Data) -> Data {
        Data(SHA256.hash(data: der(point: point)))
    }

    /// Whether `key` is a P-256 key (by its attributes: type and 256-bit size),
    /// whatever holds it. The point shape alone is not the check.
    static func isP256(_ key: SecKey) -> Bool {
        guard let pub = SecKeyCopyPublicKey(key).map({ $0 }) ?? Optional(key),
              let attrs = SecKeyCopyAttributes(pub) as? [String: Any],
              (attrs[kSecAttrKeyType as String] as? String) == (kSecAttrKeyTypeECSECPrimeRandom as String),
              (attrs[kSecAttrKeySizeInBits as String] as? Int) == 256 else { return false }
        return true
    }

    /// The fingerprint of a P-256 public (or private) key; nil for any other
    /// kind of key.
    static func fingerprint(of key: SecKey) -> Data? {
        guard isP256(key),
              let pub = SecKeyCopyPublicKey(key) ?? Optional(key),
              let point = SecKeyCopyExternalRepresentation(pub, nil) as Data?,
              point.count == 65, point.first == 0x04 else { return nil }
        return fingerprint(point: point)
    }

    /// The fingerprint of a certificate's key when it is P-256, else nil.
    /// Nothing else about the certificate is looked at.
    static func fingerprint(of certificate: SecCertificate) -> Data? {
        SecCertificateCopyKey(certificate).flatMap { fingerprint(of: $0) }
    }
}

/// The Mac ID: Crockford base32 of the fingerprint's first 10 bytes (80 bits),
/// 16 characters. It keys saved Macs; a device always checks
/// `macID == MacID.make(fingerprint)`.
enum MacID {
    static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    static func make(fingerprint: Data) -> String {
        let bytes = [UInt8](fingerprint.prefix(10))
        guard bytes.count == 10 else { return "" }
        var out = ""
        var buffer = 0, bits = 0
        for b in bytes {
            buffer = (buffer << 8) | Int(b); bits += 8
            while bits >= 5 {
                bits -= 5
                out.append(alphabet[(buffer >> bits) & 31])
            }
            buffer &= (1 << bits) - 1
        }
        return out
    }

    /// Whether `text` is 16 characters of the Crockford alphabet.
    static func isWellFormed(_ text: String) -> Bool {
        text.count == 16 && text.allSatisfy { alphabet.contains($0) }
    }
}

/// A key and the certificate made from it, ready for TLS: what the TLS
/// options present. The host builds one from its stored key at launch, the
/// device from its own.
struct RemoteIdentity {
    let privateKey: SecKey
    let certificate: SecCertificate
    let certificateDER: Data
    /// SHA-256 of the SPKI: this identity's pin.
    let fingerprint: Data
    /// The `sec_identity_t` the TLS options present (a `SecIdentityRef`).
    let tls: sec_identity_t

    /// Builds the certificate and the TLS identity for `privateKey` (P-256).
    /// Nil when the key is not P-256, cannot sign, or the system refuses.
    init?(privateKey: SecKey) {
        var signingError: CFError?
        self.init(privateKey: privateKey, signingError: &signingError)
    }

    init?(privateKey: SecKey, signingError: inout CFError?) {
        guard let fp = SPKI.fingerprint(of: privateKey),
              let der = SelfSignedCertificate.make(key: privateKey, signingError: &signingError),
              let cert = SecCertificateCreateWithData(nil, der as CFData),
              SPKI.fingerprint(of: cert) == fp,
              let identity = SecIdentityCreate(nil, cert, privateKey),
              let tls = sec_identity_create(identity) else { return nil }
        self.privateKey = privateKey
        certificate = cert
        certificateDER = der
        fingerprint = fp
        self.tls = tls
    }

    /// The first characters of the Mac ID form of a fingerprint, for log lines
    /// and lists.
    static func shortName(_ fingerprint: Data) -> String { String(MacID.make(fingerprint: fingerprint).prefix(6)) }
}

/// A minimal X.509 v3 certificate, built by hand because no Apple API creates
/// one (`SecCertificateCreateWithData` only parses). Self-signed with `key`
/// (a P-256 private key) by ECDSA with SHA-256: version 3, no extensions, a
/// 16-byte random serial, issuer = subject = a CN of 16 random hex characters
/// (it names nothing), valid from 2026-01-01 to 9999-12-31. Nil if the key
/// cannot sign.
enum SelfSignedCertificate {
    static func make(key: SecKey) -> Data? {
        var signingError: CFError?
        return make(key: key, signingError: &signingError)
    }

    static func make(key: SecKey, signingError: inout CFError?) -> Data? {
        guard let pub = SecKeyCopyPublicKey(key),
              let point = SecKeyCopyExternalRepresentation(pub, nil) as Data?, point.count == 65 else { return nil }
        var cn = [UInt8](repeating: 0, count: 8)
        var serial = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, cn.count, &cn) == errSecSuccess,
              SecRandomCopyBytes(kSecRandomDefault, serial.count, &serial) == errSecSuccess else { return nil }
        serial[0] = (serial[0] & 0x7F) | 0x01
        let hex = cn.map { String(format: "%02x", $0) }.joined()
        let name = DER.sequence([DER.set([DER.sequence([DER.oid(DER.commonName), DER.tlv(0x0C, Array(hex.utf8))])])])
        let algorithm = DER.sequence([DER.oid(DER.ecdsaWithSHA256)])
        let tbs = DER.sequence([
            DER.tlv(0xA0, DER.integer([2])),                      // [0] EXPLICIT version: v3
            DER.integer(serial),
            algorithm,
            name,                                                 // issuer
            DER.sequence([DER.tlv(0x17, Array("260101000000Z".utf8)),     // UTCTime
                          DER.tlv(0x18, Array("99991231235959Z".utf8))]), // GeneralizedTime
            name,                                                 // subject
            [UInt8](SPKI.der(point: point)),
        ])
        let tbsData = Data(tbs)
        var error: Unmanaged<CFError>?
        guard let sig = SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256,
                                              tbsData as CFData, &error) as Data? else {
            signingError = error?.takeRetainedValue()
            return nil
        }
        return Data(DER.sequence([tbs, algorithm, DER.bitString([UInt8](sig))]))
    }
}

/// P-256 keys that live only in memory (proof fixtures) or in the Keychain
/// (the device store). The app's Keychain keys are made by DeviceIdentity.
enum RemoteKey {
    /// A fresh P-256 private key, never stored anywhere.
    static func generate() -> SecKey? {
        let attrs: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
                                    kSecAttrKeySizeInBits as String: 256]
        return SecKeyCreateRandomKey(attrs as CFDictionary, nil)
    }

    /// The public key's 65-byte X9.63 point (04 || X || Y).
    static func publicPoint(_ key: SecKey) -> Data? {
        let pub = SecKeyCopyPublicKey(key) ?? key
        guard let d = SecKeyCopyExternalRepresentation(pub, nil) as Data?, d.count == 65 else { return nil }
        return d
    }
}

/// Just enough DER for one certificate and one SPKI.
enum DER {
    static let ecPublicKey: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01]
    static let prime256v1: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07]
    static let ecdsaWithSHA256: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02]
    static let commonName: [UInt8] = [0x55, 0x04, 0x03]

    static func length(_ n: Int) -> [UInt8] {
        if n < 0x80 { return [UInt8(n)] }
        var bytes: [UInt8] = []
        var v = n
        while v > 0 { bytes.insert(UInt8(v & 0xFF), at: 0); v >>= 8 }
        return [0x80 | UInt8(bytes.count)] + bytes
    }
    static func tlv(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] { [tag] + length(content.count) + content }
    static func sequence(_ parts: [[UInt8]]) -> [UInt8] { tlv(0x30, parts.flatMap { $0 }) }
    static func set(_ parts: [[UInt8]]) -> [UInt8] { tlv(0x31, parts.flatMap { $0 }) }
    static func oid(_ bytes: [UInt8]) -> [UInt8] { tlv(0x06, bytes) }
    static func integer(_ bytes: [UInt8]) -> [UInt8] {
        var b = bytes
        while b.count > 1 && b[0] == 0x00 && (b[1] & 0x80) == 0 { b.removeFirst() }
        if let first = b.first, first & 0x80 != 0 { b.insert(0x00, at: 0) }
        return tlv(0x02, b)
    }
    static func bitString(_ bytes: [UInt8]) -> [UInt8] { tlv(0x03, [0x00] + bytes) }
}

/// The device key's rules (upstream #140), pure: what the Keychain's answer
/// about the key under a tag means at launch for the saved Macs, at a pairing
/// or a TLS dial, and right after a key is made. A saved Mac is only as good
/// as this key: the Mac knows the key it paired, so a record whose key the
/// next launch cannot find is useless, and the launch clears it.
enum DeviceKeyPolicy {
    /// The Keychain's answer to the key query under one tag.
    enum Answer: Equatable {
        case found, notFound
        case failed(Int32)
    }

    /// errSecItemNotFound, said when a key made now is not given back and the
    /// add said nothing else.
    static let itemNotFound: Int32 = -25300

    /// At launch: the saved Macs are cleared only when every tag this build
    /// uses says there is no key (a restore from another device's backup,
    /// where the key, ThisDeviceOnly, did not travel). Any other answer is no
    /// proof, and clearing on it would lose pairings the key still serves.
    static func clearsSavedMacs(_ answers: [Answer]) -> Bool {
        !answers.isEmpty && answers.allSatisfy { $0 == .notFound }
    }

    enum Load: Equatable {
        case use, make
        case fail(Int32)
    }

    /// At a pairing or a TLS dial, with no key in memory yet: the key found is
    /// used; a key is made only when the Keychain says there is none. Any
    /// other answer fails that pairing or dial with its status.
    static func load(_ answer: Answer) -> Load {
        switch answer {
        case .found: return .use
        case .notFound: return .make
        case .failed(let status): return .fail(status)
        }
    }

    enum Made: Equatable {
        case use, add
        case fail(Int32)
    }

    /// Right after a key is made: used once the Keychain gives back this very
    /// key under the tag, as the next launch looks for it; not given back,
    /// added once by itself; still not given back, the pairing fails with the
    /// Keychain's status. A key the next launch cannot find would serve this
    /// launch alone.
    static func made(readBack: Answer, added: Int32?) -> Made {
        if readBack == .found { return .use }
        guard let added else { return .add }
        if case .failed(let status) = readBack { return .fail(status) }
        return .fail(added != 0 ? added : itemNotFound)
    }
}
