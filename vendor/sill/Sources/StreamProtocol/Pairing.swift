import Foundation
import Network
import Security
import CryptoKit
import CommonCrypto

// Pairing (docs/remote-access-plan.md §3.5–3.6): the typed code, the proofs both sides exchange,
// the Bonjour recognition tag and the appshare://pair link. Shared by the Mac, the device and the
// checks; the vectors in the plan were computed in Python and these functions must match them.

/// The six-digit typed code: six uniformly random digits, shown as two runs of three with a gap
/// ("482 913"), on the Mac and in the device's six boxes alike. Digits, so the Duo's number pad
/// works. One window holds one code: used once, for 5 minutes, at most five wrong proofs spaced
/// out, then stopped (PairingWindow). A code this short cannot be a plain key: a relay could
/// grind it offline from an intercepted proof. So a typed code runs PairingPAKE (a CPace-style
/// password-authenticated exchange), and pairs only after the comparison
/// (PairingCompareCode.isRequired): a relay in the middle shows different digits.
public enum PairingCode {
    public static let length = 6

    /// A fresh code: 6 ASCII digits from SecRandomCopyBytes by rejection sampling (a byte of 250 or
    /// more is drawn again), so every digit is equally likely. Nil only if the random source fails.
    public static func generate() -> String? {
        var digits: [Int] = []
        while digits.count < length {
            var bytes = [UInt8](repeating: 0, count: 16)
            guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
            for b in bytes where b < 250 && digits.count < length { digits.append(Int(b % 10)) }
        }
        return digits.map(String.init).joined()
    }

    /// Why typed input is not a code yet: the device says so locally and sends nothing.
    public enum Problem: Error, Equatable, Sendable {
        /// "A code has 6 digits."
        case length
    }

    /// `input` as a code: spaces and hyphens removed, exactly 6 ASCII digits.
    public static func check(_ input: String) -> Result<String, Problem> {
        let kept = input.filter { $0 != " " && $0 != "-" && $0 != "\u{00A0}" }
        guard kept.count == length, kept.allSatisfy({ $0.isASCII && $0.isNumber }) else { return .failure(.length) }
        return .success(kept)
    }

    /// "482 913": the same runs of three as the boxes (PairingCompareCode.runs).
    public static func grouped(_ code: String) -> String {
        PairingCompareCode.runs(code).joined(separator: " ")
    }
}

/// The keys and proofs of one pairing exchange. Each side takes the other's fingerprint from the
/// TLS session, never from a message, so a relay in the middle (which must present its own key to
/// the device) makes the device's proof bind the wrong fingerprint and the Mac rejects it.
///
/// - QR path: the key is the link's 16-byte secret.
/// - Typed path: not this proof at all. Six digits are too few to be a key, so the typed path
///   runs PairingPAKE (a CPace-style exchange over X25519) and `codeKey` below is the old,
///   offline-grindable key that the host no longer accepts.
/// - proof_D = HMAC-SHA256(key, "appshare-pair-v1 device" ‖ 0x00 ‖ fp_device ‖ fp_mac)
/// - proof_M = HMAC-SHA256(key, "appshare-pair-v1 mac" ‖ 0x00 ‖ fp_mac ‖ fp_device)
public enum PairingProof {
    public static let rounds: UInt32 = 600_000
    static let label = "appshare-pair-v1"

    /// The typed path's key. Nil for a code that is not 6 digits or if CommonCrypto fails.
    public static func codeKey(code: String, macFingerprint: Data) -> SymmetricKey? {
        guard code.count == PairingCode.length, code.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        var salt = Data(label.utf8)
        salt.append(macFingerprint)
        let password = Array(code.utf8)
        var out = [UInt8](repeating: 0, count: 32)
        let status = password.withUnsafeBufferPointer { pw in
            salt.withUnsafeBytes { s in
                pw.baseAddress!.withMemoryRebound(to: CChar.self, capacity: pw.count) { p in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), p, pw.count,
                                         s.bindMemory(to: UInt8.self).baseAddress, s.count,
                                         CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), rounds, &out, out.count)
                }
            }
        }
        return status == kCCSuccess ? SymmetricKey(data: out) : nil
    }

    /// The QR path's key: the link's secret.
    public static func qrKey(secret: Data) -> SymmetricKey { SymmetricKey(data: secret) }

    static func deviceMessage(deviceFingerprint: Data, macFingerprint: Data) -> Data {
        var m = Data("\(label) device".utf8); m.append(0); m.append(deviceFingerprint); m.append(macFingerprint)
        return m
    }

    static func macMessage(macFingerprint: Data, deviceFingerprint: Data) -> Data {
        var m = Data("\(label) mac".utf8); m.append(0); m.append(macFingerprint); m.append(deviceFingerprint)
        return m
    }

    /// proof_D, which the device sends in kind 19. `macFingerprint` is the Mac's key as this device
    /// saw it in the TLS session.
    public static func deviceProof(key: SymmetricKey, deviceFingerprint: Data, macFingerprint: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: deviceMessage(deviceFingerprint: deviceFingerprint, macFingerprint: macFingerprint), using: key))
    }

    /// proof_M, which the Mac sends in kind 20.
    public static func macProof(key: SymmetricKey, macFingerprint: Data, deviceFingerprint: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: macMessage(macFingerprint: macFingerprint, deviceFingerprint: deviceFingerprint), using: key))
    }

    /// The Mac's check of proof_D, in constant time.
    public static func isValidDeviceProof(_ proof: Data, key: SymmetricKey, deviceFingerprint: Data, macFingerprint: Data) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(proof, authenticating: deviceMessage(deviceFingerprint: deviceFingerprint, macFingerprint: macFingerprint), using: key)
    }

    /// The device's check of proof_M, in constant time.
    public static func isValidMacProof(_ proof: Data, key: SymmetricKey, macFingerprint: Data, deviceFingerprint: Data) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(proof, authenticating: macMessage(macFingerprint: macFingerprint, deviceFingerprint: deviceFingerprint), using: key)
    }
}

/// The six digits the Mac and the device both show before either trusts the other (the
/// comparison). They come from proof_M, which only a holder of K can make, and which binds both
/// TLS keys of this very connection. A relay in the middle has a different key on each side, so the
/// two screens show different digits. Each side computes them on its own: the Mac from the proof_M it
/// is about to send, the device from the proof_M it expects. The digits never go over the wire.
public enum PairingCompareCode {
    static let label = "appshare-pair-v1 compare"

    /// "482913": six ASCII digits.
    public static func code(macProof: Data) -> String {
        var material = Data(label.utf8)
        material.append(0)
        material.append(macProof)
        let digest = Array(SHA256.hash(data: material))
        let value = digest.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) } % 1_000_000
        return String(format: "%06u", value)
    }

    /// Whether a pairing by `method` may be trusted only after the comparison, on the Mac (a kind 19
    /// without `compare` is refused) and on the device (a kind 20 ok without `compared` saves
    /// nothing): the typed code, whose 10⁶ values an intercepted proof can be ground against. The
    /// QR's 16-byte secret cannot be.
    public static func isRequired(method: String) -> Bool { method == PairRequest.code }

    /// Whether a device may save the Mac after a kind 20 ok that it checked (proof_M, Mac ID):
    /// always for the QR, and for the typed code only when the Mac said both people compared.
    public static func deviceMaySave(method: String, compared: Bool?) -> Bool {
        !isRequired(method: method) || compared == true
    }

    /// The tiles' rows as both screens lay them out: runs of `width` digits, left to right, the last
    /// one shorter when the count does not divide ("396987" → ["396", "987"]).
    public static func runs(_ code: String, width: Int = 3) -> [String] {
        guard width > 0 else { return [code] }
        var out: [String] = []
        var run = ""
        for digit in code {
            run.append(digit)
            if run.count == width { out.append(run); run = "" }
        }
        if !run.isEmpty { out.append(run) }
        return out
    }
}

/// The two answers a comparison needs before the Mac trusts a device: its own person's Trust and
/// the device person's Codes Match, each sent on the same pairing connection the proof came on.
/// Either answer may come first. A no from either side, at any time, ends it with nothing saved;
/// the Mac grants only once both said yes.
public struct PairingComparisonVotes: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable { case waiting, trust, decline }

    /// nil: not answered yet.
    public var mac: Bool?
    public var device: Bool?

    public init(mac: Bool? = nil, device: Bool? = nil) { self.mac = mac; self.device = device }

    public var outcome: Outcome {
        if mac == false || device == false { return .decline }
        return mac == true && device == true ? .trust : .waiting
    }

    /// The command-line host's Trust: a typed line that is "y" or "yes" (any case, spaces around).
    /// Anything else is Don't Trust.
    public static func macAccepts(typed line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return t == "y" || t == "yes"
    }

    /// The command-line host's answer for one comparison. `terminalCanAnswer` is whether stdin is
    /// a terminal: with none, nobody can accept, so it declines at once instead of waiting on input
    /// that never comes. With one, only a typed "y" or "yes" trusts; no line (input closed) declines.
    public static func macAnswer(typed line: String?, terminalCanAnswer: Bool) -> Bool {
        guard terminalCanAnswer, let line else { return false }
        return macAccepts(typed: line)
    }
}

/// The Bonjour TXT record's `r`: recognises a saved Mac on a network whatever its Bonjour name
/// ("Mac (2)" after a clash, a renamed Mac, a stranger's Mac of the same name at a café) without
/// broadcasting a stable identifier. base64url (16 characters) of 12 bytes: `p ‖
/// HMAC-SHA256(recognitionKey, "appshare-tag-v1" ‖ p)[0..<6]`, where `p` is 6 fresh random bytes at
/// every registration. Replayable, so a recognition hint and never authentication.
public enum RecognitionTag {
    /// The TXT key.
    public static let txtKey = "r"
    static let label = "appshare-tag-v1"

    /// A tag for `recognitionKey` (32 bytes). `nonce` (6 bytes) is for the checks' vector; left
    /// out, a fresh random one is drawn. Nil only if the random source fails.
    public static func make(recognitionKey: Data, nonce: Data? = nil) -> String? {
        var p = [UInt8](repeating: 0, count: 6)
        if let nonce, nonce.count == 6 {
            p = [UInt8](nonce)
        } else if SecRandomCopyBytes(kSecRandomDefault, p.count, &p) != errSecSuccess {
            return nil
        }
        var tag = Data(p)
        tag.append(mac(recognitionKey: recognitionKey, nonce: Data(p)))
        return Base64URL.encode(tag)
    }

    /// Whether `tag` was made with `recognitionKey`. Constant time in the 6 compared bytes.
    public static func matches(_ tag: String, recognitionKey: Data) -> Bool {
        guard let bytes = Base64URL.decode(tag), bytes.count == 12 else { return false }
        let expected = mac(recognitionKey: recognitionKey, nonce: bytes.prefix(6))
        var diff: UInt8 = 0
        for (a, b) in zip(expected, bytes.suffix(6)) { diff |= a ^ b }
        return diff == 0
    }

    static func mac(recognitionKey: Data, nonce: Data) -> Data {
        var message = Data(label.utf8)
        message.append(nonce)
        return Data(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: recognitionKey)).prefix(6))
    }
}

/// The Bonjour TXT record's `p` (docs/home-pairing-plan.md §3.2), beside the recognition tag `r`:
/// how the home door speaks. "1": TLS, paired devices only (Require pairing on); "0": TLS, any
/// device (Require pairing off). No `p`: a plain door (Sill.app from before pairing at home, or
/// SillHost without --pairing). Any other value reads as "1", the safe side. A device reads it
/// before it dials, so it never dials TLS at a plain door, nor plain at a TLS one, by accident.
/// Not an identifier, and not authentication: anyone can advertise any `p`, which is why a saved
/// Mac's rows are always dialed pinned, whatever its record says.
public enum HomeDoorTXT {
    /// The TXT key.
    public static let key = "p"

    public enum Door: Equatable, Sendable {
        /// No `p`: plain TCP and no pairing.
        case plain
        /// `p=1`, or any value but "0": TLS, paired devices only.
        case pairingRequired
        /// `p=0`: TLS, any device.
        case open
    }

    /// The value a TLS home door advertises.
    public static func value(requirePairing: Bool) -> String { requirePairing ? "1" : "0" }

    /// The door a TXT record's keys and values describe. Keys are case-insensitive (RFC 6763
    /// §6.4): "p", else "P".
    public static func door(_ txt: [String: String]) -> Door {
        guard let value = txt[key] ?? txt[key.uppercased()] else { return .plain }
        return value == "0" ? .open : .pairingRequired
    }

    /// The door a received record describes, entry by entry: what a device reads. A `p` without a
    /// value (a boolean attribute, which NWTXTRecord's `dictionary` leaves out: measured
    /// 2026-09-25) reads as "1", like any value but "0", rather than as a plain door.
    public static func door(_ record: NWTXTRecord) -> Door {
        switch record.getEntry(for: key) {
        case nil: return .plain
        case .string(let value)?: return value == "0" ? .open : .pairingRequired
        default: return .pairingRequired          // no value, an empty one, or bytes
        }
    }
}

/// The QR code's content, also a link another app can hand over (always behind a confirmation on
/// the device): `appshare://pair?v=1&m=<macID>&k=<fp>&s=<secret>&n=<Mac name>&p=<port>&a=<address>…`.
/// About 230 bytes: a version 11 QR code at level M.
public struct PairLink: Hashable, Sendable {
    public static let maxAddresses = 5
    public static let nameLimit = 64

    /// 16 Crockford characters; always `MacID.make(fingerprint)`.
    public var macID: String
    /// The Mac's pin: SHA-256 of its SPKI (32 bytes; 43 characters in the link).
    public var fingerprint: Data
    /// The QR path's one-time key (16 bytes; 22 characters in the link).
    public var secret: Data
    /// The Mac's name after SafeText, at most 64 characters; "Mac" when the link had none.
    public var name: String
    /// The remote port (1–65535).
    public var port: Int
    /// At most 5, in the Mac's dial order; each with its own port when it has one.
    public var addresses: [ParsedAddress]

    public init(fingerprint: Data, secret: Data, name: String, port: Int, addresses: [ParsedAddress]) {
        macID = MacID.make(fingerprint: fingerprint)
        self.fingerprint = fingerprint
        self.secret = secret
        let clean = SafeText.label(name, limit: Self.nameLimit)
        self.name = clean.isEmpty ? "Mac" : clean
        self.port = port
        self.addresses = Array(addresses.prefix(Self.maxAddresses))
    }

    /// Why a link was refused.
    public enum Failure: Error, Equatable, Sendable {
        /// Not a appshare://pair URL at all.
        case notALink
        /// `v` missing or not 1.
        case version
        /// `m`, `k`, `s` or `p` missing, repeated or malformed.
        case field(String)
        /// `m` is not the Mac ID of `k`.
        case macIDMismatch
        /// An `a` the address parser refuses.
        case address(String)
    }

    /// The link as the QR code carries it. Values are percent-encoded down to RFC 3986's unreserved
    /// characters and ":" (URLComponents would leave "&" and "=" inside a value as they are, and a
    /// Mac named "Tom & Jerry" would split the query).
    public var url: String {
        var items: [(String, String)] = [("v", "1"), ("m", macID), ("k", Base64URL.encode(fingerprint)),
                                         ("s", Base64URL.encode(secret)), ("n", name), ("p", String(port))]
        items += addresses.prefix(Self.maxAddresses).map { ("a", $0.text) }
        return "appshare://pair?" + items.map { "\($0.0)=\(Self.escape($0.1))" }.joined(separator: "&")
    }

    static func escape(_ s: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    /// Parses a link. Refuses `v ≠ 1`; a missing, repeated or malformed `m`, `k`, `s` or `p`;
    /// `m ≠ MacID(k)`; any `a` the address parser refuses. Ignores unknown parameters, keeps the
    /// first 5 addresses, and cleans `n` with SafeText.
    public static func parse(_ text: String) -> Result<PairLink, Failure> {
        guard let c = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              c.scheme?.lowercased() == "appshare", c.host?.lowercased() == "pair", c.path.isEmpty || c.path == "/",
              let items = c.queryItems else { return .failure(.notALink) }
        func single(_ key: String) -> Result<String, Failure> {
            let values = items.filter { $0.name == key }
            guard values.count == 1, let v = values[0].value, !v.isEmpty else { return .failure(.field(key)) }
            return .success(v)
        }
        guard case .success(let v) = single("v") else { return .failure(.version) }
        guard v == "1" else { return .failure(.version) }
        guard case .success(let m) = single("m"), MacID.isWellFormed(m) else { return .failure(.field("m")) }
        guard case .success(let k) = single("k"), let fp = Base64URL.decode(k), fp.count == 32 else { return .failure(.field("k")) }
        guard case .success(let s) = single("s"), let secret = Base64URL.decode(s), secret.count == 16 else { return .failure(.field("s")) }
        guard case .success(let p) = single("p"), p.count <= 5, p.allSatisfy({ $0.isASCII && $0.isNumber }),
              let port = Int(p), (1...65535).contains(port) else { return .failure(.field("p")) }
        guard m == MacID.make(fingerprint: fp) else { return .failure(.macIDMismatch) }
        var addresses: [ParsedAddress] = []
        for item in items where item.name == "a" {
            guard let raw = item.value, case .success(let a) = AddressParser.parse(raw) else { return .failure(.address(item.value ?? "")) }
            addresses.append(a)
        }
        let names = items.filter { $0.name == "n" }
        return .success(PairLink(fingerprint: fp, secret: secret, name: names.first?.value ?? "", port: port, addresses: addresses))
    }
}
