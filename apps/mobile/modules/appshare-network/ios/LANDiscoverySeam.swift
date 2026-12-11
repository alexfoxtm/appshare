import CryptoKit
import Foundation

// AppShare 0.7 native LAN discovery activation slice, round 1/3: paired-Mac
// candidate seam only. No live connection, no Bonjour browse/resolve/scan,
// no route activation, no host changes, no fallback to embedded Desktop.
//
// Ported pure logic from the pinned Mac at
// 612a9efd5acbb0de3a5f366f1fd5fa4bd4728e02 (Apache-2.0, see module README):
//   vendor/sill/Sources/StreamProtocol/Pairing.swift
//     (RecognitionTag tag/matches, HomeDoorTXT door)
//   vendor/sill/iOSClient/RemoteDialPolicy.swift
//     (isVPNAddress, isLocalLiteral, validLinkLiteral, isLocalName)
//   vendor/sill/iOSClient/RemoteConnector.swift
//     (Bonjour route gating: wifi/wiredEthernet only, local. domain)
//   vendor/sill-android/app/src/main/kotlin/sill/android/Discovery.kt
//     (SERVICE_TYPE "_appshare._tcp", TXT r/p, FoundMac match by tag)
//   vendor/sill-android/app/src/main/kotlin/sill/android/MainActivity.kt
//     (matchPaired: tag match only, never name/address)
//   vendor/sill/Sources/StreamProtocol/RemoteTLS.swift + RemoteIdentity.swift
//     (trust model: pin-only TLS verify, ALPN appshare/1; names/dates/chains
//     mean nothing)
//
// Ownership: this file only. It does not edit the active T1/T2 scanner,
// Android B1, W1/session, config/JS/host files. It compiles into the pod
// (top-level *.swift) but runs nothing by itself: every entry point is a
// pure function over fixtures/caller-supplied advertisements. Live Bonjour
// and TLS dial are later rounds.
//
// Contract (exact home/LAN service/door):
// - Service: "_appshare._tcp", domain "local." (case-insensitive "local").
// - TXT: "r" = 12-byte recognition tag (base64url, 16 chars: 6-byte nonce p
//   || HMAC-SHA256(recognitionKey, "appshare-tag-v1" || p)[0..<6]).
//   "p" = home door: absent -> plain (pre-pairing/test host, never a paired
//   candidate); "0" -> open (TLS, any device); any other value -> pairing
//   required (TLS, paired devices only). Keys case-insensitive (RFC 6763).
// - Advertisement is a HINT only. TXT/name/address prove nothing. A
//   candidate exists only when the tag matches a saved record's
//   recognitionKey (constant-time 6-byte compare) AND the saved record is
//   valid (PairedMacs.isValid: peer non-empty, macID == MacID(pin), pin 32B,
//   recognitionKey 32B). The later verified TLS/ALPN dial pins the saved
//   fingerprint (never the advertisement) and speaks appshare/1 with a kind
//   23 hello first.
// - Host literal policy (fixture only, no DNS on this Mac in this round):
//   private IPv4 (10/8, 172.16/12, 192.168/16, 169.254 link-local), ULA
//   fc00::/7 or fe80::/10; loopback only when allowLoopback (DEBUG
//   simulator). Never Tailscale (100.64/10, fd7a:115c:a1e0::/48,
//   .ts.net), never public/external. Interface must be wifi/wiredEthernet.
//   Port 1...65535. Zone scopes (%en0) pass through only for link-local
//   IPv6 in the full dial; the fixture keeps the literal check pure.
// - Pins/recognition secrets never cross to JS: public chooser lists carry
//   peer/macID/name only (PairedMacs.publicList). This seam returns the
//   saved peer/macID plus the hint; the TLS layer re-pins the saved 32B pin.

/// The home/LAN door a TXT record describes. Never authentication: anyone
/// can advertise any p, which is why a saved Mac is always dialed pinned.
enum LANDoor: Equatable {
    /// No p: plain door (pre-pairing host or test host). Never a paired
    /// candidate in this slice.
    case plain
    /// p=1 (or any value but "0"): TLS, paired devices only.
    case pairingRequired
    /// p=0: TLS, any device.
    case open
}

/// Bonjour TXT recognition tag (Pairing.swift RecognitionTag, pinned).
/// Replayable hint, never authentication.
enum LANRecognitionTag {
    static let txtKey = "r"
    static let label = "appshare-tag-v1"

    /// Whether tag was made with recognitionKey (32B). Constant-time in
    /// the 6 compared bytes. False for malformed tags (not 12B canonical
    /// base64url) or key-size mismatch.
    static func matches(_ tag: String, recognitionKey: Data) -> Bool {
        guard recognitionKey.count == 32,
              let bytes = Base64URL.decode(tag), bytes.count == 12 else { return false }
        let expected = mac(recognitionKey: recognitionKey, nonce: bytes.prefix(6))
        var diff: UInt8 = 0
        for (a, b) in zip(expected, bytes.suffix(6)) { diff |= a ^ b }
        return diff == 0
    }

    static func mac(recognitionKey: Data, nonce: Data) -> Data {
        var message = Data(label.utf8)
        message.append(nonce)
        let key = SymmetricKey(data: recognitionKey)
        return Data(HMAC<SHA256>.authenticationCode(for: message, using: key).prefix(6))
    }
}

/// One validated server advertisement as the caller observed it (fixture in
/// this round; live Bonjour resolution in a later round). The host string is
/// a numeric literal hint here — names are never resolved in this slice.
struct LANAdvertisement {
    var serviceName: String
    var serviceType: String
    var domain: String
    /// Raw TXT keys/values as observed (case preserved; lookup is
    /// case-insensitive per RFC 6763 6.4).
    var txt: [String: String]
    /// Numeric literal hint (no brackets, zone after % kept). Empty means
    /// "no literal in this fixture".
    var hostLiteral: String
    var port: Int
    var interfaceName: String
    /// "wifi", "wiredEthernet", or anything else the system reports.
    var interfaceKind: String

    init(serviceName: String, serviceType: String = LANDiscoverySeam.serviceType,
         domain: String = "local.", txt: [String: String] = [:],
         hostLiteral: String = "", port: Int = 0,
         interfaceName: String = "", interfaceKind: String = "") {
        self.serviceName = serviceName
        self.serviceType = serviceType
        self.domain = domain
        self.txt = txt
        self.hostLiteral = hostLiteral
        self.port = port
        self.interfaceName = interfaceName
        self.interfaceKind = interfaceKind
    }
}

/// A bounded candidate for a later verified TLS/ALPN dial from an already
/// paired device. The pin itself is NOT carried: the dial re-pins the saved
/// 32B fingerprint for peer/macID.
struct LANMatchedCandidate: Equatable {
    var peer: String
    var macID: String
    var name: String
    var serviceName: String
    var hostHint: String
    var port: Int
    var interfaceName: String
    var door: LANDoor
}

enum LANDiscoverySeam {
    static let serviceType = "_appshare._tcp"
    static let sessionALPN = "appshare/1"
    static let maxCandidates = 16

    /// The door a TXT record describes. Lookup is case-insensitive ("p"/"P").
    /// A valueless p (NWTXTRecord drops it) reads as pairingRequired.
    static func door(_ txt: [String: String]) -> LANDoor {
        let lowered = Dictionary(uniqueKeysWithValues: txt.map { ($0.key.lowercased(), $0.value) })
        guard let value = lowered["p"] else { return .plain }
        return value == "0" ? .open : .pairingRequired
    }

    static func tag(_ txt: [String: String]) -> String? {
        let lowered = Dictionary(uniqueKeysWithValues: txt.map { ($0.key.lowercased(), $0.value) })
        return lowered["r"] ?? lowered["R"]
    }

    /// Tailscale shapes: 100.64/10, fd7a:115c:a1e0::/48, .ts.net. Whatever
    /// kind a record claims, these are never a LAN candidate.
    static func isVPNAddress(_ host: String) -> Bool {
        let bare = String(host.split(separator: "%", maxSplits: 1).first ?? Substring(host))
        if let v4 = parseIPv4(bare) { return v4[0] == 100 && v4[1] & 0xC0 == 64 }
        if bare.contains(":") {
            var addr = in6_addr()
            guard bare.withCString({ inet_pton(AF_INET6, $0, &addr) }) == 1 else { return false }
            return withUnsafeBytes(of: &addr) { bytes in
                bytes.prefix(6).elementsEqual([0xFD, 0x7A, 0x11, 0x5C, 0xA1, 0xE0])
            }
        }
        let lower = bare.lowercased()
        return lower == "ts.net" || lower.hasSuffix(".ts.net") || lower.hasSuffix(".ts.net.")
    }

    /// Numeric LAN literals only (no DNS). Mirrors RemoteDialPolicy
    /// isLocalLiteral without the VPN carve-out duplicated: VPN refused
    /// first, then RFC1918/link-local/ULA, loopback only when allowed.
    static func isLocalLiteral(_ host: String, allowLoopback: Bool) -> Bool {
        let parts = host.split(separator: "%", omittingEmptySubsequences: false)
        guard let first = parts.first, parts.count <= 2 else { return false }
        let literal = String(first)
        guard !isVPNAddress(literal) else { return false }
        if let v4 = parseIPv4(literal) {
            return v4[0] == 10
                || (v4[0] == 172 && v4[1] & 0xF0 == 16)
                || (v4[0] == 192 && v4[1] == 168)
                || (v4[0] == 169 && v4[1] == 254)
                || (allowLoopback && v4[0] == 127)
        }
        var addr = in6_addr()
        guard literal.withCString({ inet_pton(AF_INET6, $0, &addr) }) == 1 else { return false }
        let linkLocal = withUnsafeBytes(of: &addr) { bytes -> Bool in
            let uniqueLocal = bytes[0] & 0xFE == 0xFC
            let link = bytes[0] == 0xFE && bytes[1] & 0xC0 == 0x80
            let loop = bytes.prefix(15).allSatisfy { $0 == 0 } && bytes[15] == 1
            return uniqueLocal || link || (allowLoopback && loop)
        }
        guard linkLocal else { return false }
        if parts.count == 2 {
            // A zone is meaningful only on a link-local IPv6 literal.
            var raw = in6_addr()
            guard !parts[1].isEmpty,
                  literal.withCString({ inet_pton(AF_INET6, $0, &raw) }) == 1,
                  withUnsafeBytes(of: &raw, { $0[0] == 0xFE && ($0[1] & 0xC0) == 0x80 }) else { return false }
        }
        return true
    }

    static func validLinkLiteral(_ host: String, port: Int, allowLoopback: Bool) -> Bool {
        guard (1...65535).contains(port) else { return false }
        return isLocalLiteral(host, allowLoopback: allowLoopback)
    }

    static func isLocalName(_ host: String, allowLoopback: Bool) -> Bool {
        let lower = host.lowercased()
        return lower.hasSuffix(".local") || lower.hasSuffix(".local.")
            || (allowLoopback && (lower == "localhost" || lower == "localhost."))
    }

    /// Pure candidate selection over fixtures. No DNS, no sockets, no
    /// Bonjour. Each advertisement must: exact service type, local. domain,
    /// wifi/wired interface, valid port, LAN literal hint, non-plain door,
    /// and a tag matching exactly one saved record's recognitionKey. The
    /// advertisement never supplies trust: the returned hint carries the
    /// saved peer/macID for a later pinned appshare/1 + hello dial.
    static func select(advertisements: [LANAdvertisement],
                       saved: [PairedMac],
                       allowLoopback: Bool = false) -> [LANMatchedCandidate] {
        var out: [LANMatchedCandidate] = []
        for advert in advertisements {
            guard out.count < maxCandidates else { break }
            guard advert.serviceType == serviceType else { continue }
            let domain = advert.domain.lowercased()
            guard domain == "local." || domain == "local" else { continue }
            guard !advert.serviceName.isEmpty else { continue }
            guard advert.interfaceKind == "wifi" || advert.interfaceKind == "wiredEthernet" else { continue }
            guard validLinkLiteral(advert.hostLiteral, port: advert.port, allowLoopback: allowLoopback) else { continue }
            let doorValue = door(advert.txt)
            guard doorValue != .plain else { continue }
            guard let tagValue = tag(advert.txt), !tagValue.isEmpty else { continue }
            guard let match = matchSaved(tag: tagValue, in: saved) else { continue }
            out.append(LANMatchedCandidate(peer: match.peer, macID: match.macID, name: match.name,
                                           serviceName: advert.serviceName, hostHint: advert.hostLiteral,
                                           port: advert.port, interfaceName: advert.interfaceName,
                                           door: doorValue))
        }
        return out
    }

    /// The single saved record whose recognitionKey made this tag, else nil.
    /// Zero or two-plus matches yield nil (ambiguous tags never dial).
    static func matchSaved(tag: String, in saved: [PairedMac]) -> PairedMac? {
        var hit: PairedMac?
        var count = 0
        for mac in saved {
            guard PairedMacs.isValid(mac),
                  let key = Base64URL.decode(mac.recognitionKey), key.count == 32,
                  LANRecognitionTag.matches(tag, recognitionKey: key) else { continue }
            count += 1
            if count > 1 { return nil }
            hit = mac
        }
        return hit
    }

    // MARK: - IPv4

    static func parseIPv4(_ host: String) -> [UInt8]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var out: [UInt8] = []
        for part in parts {
            guard !part.isEmpty, part.count <= 3,
                  (part.count == 1 || part.first != "0"),
                  let n = Int(part), (0...255).contains(n) else { return nil }
            out.append(UInt8(n))
        }
        return out
    }
}
