import CryptoKit
import Foundation

// AppShare 0.7 native LAN discovery selector (rounds 2/3 + browse R1/3
// hardening): paired-Mac candidate seam only. No live connection, no Bonjour
// browse/resolve/scan, no route activation, no host changes, no fallback to
// embedded Desktop.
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
//   candidate); "0" -> open (TLS, any device); any other present value,
//   including a bare valueless p, -> pairing required (TLS, paired devices
//   only). Keys case-insensitive (RFC 6763 6.4). A case-variant duplicate
//   (r/R, p/P) is ambiguous and rejects the advertisement; unrelated keys
//   are ignored and never trap. An ordinary [String: String] map already
//   loses identical duplicate wire keys.
// - Advertisement is a HINT only. TXT/name/address prove nothing. A
//   candidate exists only when the tag matches a saved record's
//   recognitionKey (constant-time 6-byte compare) AND the saved record is
//   valid (peer non-empty, macID == MacID(pin), pin 32B, recognitionKey 32B,
//   name non-blank). The later verified TLS/ALPN dial pins the saved
//   fingerprint (never the advertisement) and speaks appshare/1 with a kind
//   23 hello first. Eligibility on a private/link-local literal observed on
//   wifi/wired is necessary but not sufficient: a separate next layer must
//   still prove on-link egress and the pin + ALPN handshake.
// - Host literal policy (fixture only, no DNS on this Mac in this round):
//   strict DNS-free parse. Private IPv4 (10/8, 172.16/12, 192.168/16,
//   169.254 link-local), ULA fc00::/7, link-local fe80::/10; loopback only
//   when allowLoopback (DEBUG simulator). Signed/hex/leading-zero/overlong
//   IPv4 forms rejected; embedded NUL rejects everywhere (inet_pton would
//   otherwise truncate at the NUL and validate only the prefix). A zone (%)
//   is rejected on IPv4 and on any non-link-local IPv6; a link-local
//   literal must scope to the observed interface (present zone must equal
//   it, absent zone is materialized from it, which must be non-empty).
//   Never Tailscale (100.64/10, fd7a:115c:a1e0::/48, .ts.net), never
//   public/external, never "localhost" or any name. Interface kind must be
//   wifi/wiredEthernet with a non-empty interface name. Port 1...65535.
//   The result carries the normalized (canonical compressed IPv6,
//   scope-materialized) literal plus the observed interface.
// - Pins/recognition secrets never cross to JS: public chooser lists carry
//   peer/macID/name only (PairedMacs.publicList). This seam returns the
//   saved peer/macID plus the hint; the TLS layer re-pins the saved 32B pin.
// - 0.7 keeps negotiated local Mirror as the objective
//   (mirror-live-activation receipt, D1(b) home route): viewerModes 1 over
//   an encrypted, paired local route with a kind 23 hello carrying no
//   mirrorAutomaticControl. This slice enables no Mirror/Control/picture;
//   the later dial round negotiates the offer before reporting availability.

/// The home/LAN door a TXT record describes. Never authentication: anyone
/// can advertise any p, which is why a saved Mac is always dialed pinned.
enum LANDoor: Equatable {
    /// No p: plain door (pre-pairing host or test host). Never a paired
    /// candidate in this slice.
    case plain
    /// p=1 (or any present value but "0", including a bare p): TLS, paired
    /// devices only.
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
    /// case-insensitive per RFC 6763 6.4; a bare p arrives as an empty value).
    /// A dictionary already collapses identical duplicate wire keys; a
    /// case-variant r/R or p/P pair is ambiguous and rejects the row.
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
/// 32B fingerprint for peer/macID. hostHint is the normalized scoped
/// literal (lower-cased, link-local scope materialized) and interfaceName is
/// the observed interface that scoped it; neither proves on-link egress —
/// the next layer proves the route plus pin + ALPN.
struct LANMatchedCandidate: Equatable {
    var peer: String
    var macID: String
    var name: String
    var serviceName: String
    var hostHint: String
    var port: Int
    var interfaceName: String
    /// Observed OS interface index at resolve time (browse path only; nil
    /// from the pure selector). T4 compares it again at dial: a renumbered
    /// or replaced interface never matches on the name alone.
    var interfaceIndex: UInt32?
    var door: LANDoor
}

enum LANDiscoverySeam {
    static let serviceType = "_appshare._tcp"
    static let sessionALPN = "appshare/1"
    static let maxCandidates = 16

    /// All values advertised under a case-insensitive key. More than one
    /// entry for r/R or p/P is ambiguous (even with equal values); unrelated
    /// keys are never consulted, so they can never trap. No Dictionary
    /// construction here: building one from lowered keys would trap the
    /// process on any case-variant duplicate.
    static func txtValues(_ txt: [String: String], key: String) -> [String] {
        txt.filter { $0.key.lowercased() == key }.map { $0.value }
    }

    static func hasNUL(_ s: String) -> Bool { s.contains("\0") }

    static func hasNULTXT(_ txt: [String: String]) -> Bool {
        txt.contains { hasNUL($0.key) || hasNUL($0.value) }
    }

    /// The door a TXT record describes, or nil when p/P is ambiguous or any
    /// key/value holds an embedded NUL.
    /// Absent p reads plain; "0" reads open; any other present value —
    /// including a bare p (empty value) — reads pairingRequired.
    static func door(_ txt: [String: String]) -> LANDoor? {
        guard !hasNULTXT(txt) else { return nil }
        let values = txtValues(txt, key: "p")
        guard values.count <= 1 else { return nil }
        guard let value = values.first else { return .plain }
        return value == "0" ? .open : .pairingRequired
    }

    /// The single advertised tag, or nil when absent, empty, ambiguous, or
    /// NUL-bearing.
    static func tag(_ txt: [String: String]) -> String? {
        guard !hasNULTXT(txt) else { return nil }
        let values = txtValues(txt, key: "r")
        guard values.count == 1, !values[0].isEmpty else { return nil }
        return values[0]
    }

    /// Tailscale shapes: 100.64/10, fd7a:115c:a1e0::/48, .ts.net. Whatever
    /// kind a record claims, these are never a LAN candidate. Rejects NUL
    /// early so a truncated C string can never validate a hidden suffix.
    static func isVPNAddress(_ host: String) -> Bool {
        guard !hasNUL(host) else { return false }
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

    /// Split a literal into its bare address and optional zone. Nil when
    /// malformed (more than one %, empty bare part, empty zone, or any NUL).
    static func splitZone(_ host: String) -> (bare: String, zone: String?)? {
        guard !hasNUL(host) else { return nil }
        let parts = host.split(separator: "%", omittingEmptySubsequences: false)
        guard parts.count <= 2, let first = parts.first, !first.isEmpty else { return nil }
        if parts.count == 2 {
            let zone = String(parts[1])
            guard !zone.isEmpty, !hasNUL(zone) else { return nil }
            return (String(first), zone)
        }
        return (String(first), nil)
    }

    static func isLinkLocalIPv6(_ addr: in6_addr) -> Bool {
        withUnsafeBytes(of: addr) { $0[0] == 0xFE && ($0[1] & 0xC0) == 0x80 }
    }

    static func isUniqueLocalIPv6(_ addr: in6_addr) -> Bool {
        withUnsafeBytes(of: addr) { $0[0] & 0xFE == 0xFC }
    }

    static func isLoopbackIPv6(_ addr: in6_addr) -> Bool {
        withUnsafeBytes(of: addr) { $0.prefix(15).allSatisfy { $0 == 0 } && $0[15] == 1 }
    }

    static func isPrivateIPv4(_ bare: String, allowLoopback: Bool) -> Bool {
        guard let v4 = parseIPv4(bare) else { return false }
        return v4[0] == 10
            || (v4[0] == 172 && v4[1] & 0xF0 == 16)
            || (v4[0] == 192 && v4[1] == 168)
            || (v4[0] == 169 && v4[1] == 254)
            || (allowLoopback && v4[0] == 127)
    }

    /// Strict DNS-free validation + normalization. Returns the canonical
    /// hint (IPv4 as-is; IPv6 in compressed lowercase form; a link-local
    /// literal scoped to interfaceName, materialized when the advertisement
    /// carries no zone), or nil. A zone is rejected on IPv4 and on any
    /// non-link-local IPv6; a link-local zone must equal the observed
    /// interface (non-empty). Embedded NUL rejects (inet_pton would truncate
    /// at the NUL and validate only the prefix).
    static func normalizedLinkLiteral(_ host: String, interfaceName: String,
                                      allowLoopback: Bool) -> String? {
        guard !hasNUL(host), !hasNUL(interfaceName) else { return nil }
        guard let (bare, zone) = splitZone(host) else { return nil }
        guard !hasNUL(bare), zone.map({ !hasNUL($0) }) ?? true else { return nil }
        guard !isVPNAddress(bare) else { return nil }
        if parseIPv4(bare) != nil {
            guard zone == nil, isPrivateIPv4(bare, allowLoopback: allowLoopback) else { return nil }
            return bare
        }
        guard !bare.contains("\0") else { return nil }
        var addr = in6_addr()
        guard bare.withCString({ inet_pton(AF_INET6, $0, &addr) }) == 1 else { return nil }
        let link = isLinkLocalIPv6(addr)
        let ok = isUniqueLocalIPv6(addr) || link || (allowLoopback && isLoopbackIPv6(addr))
        guard ok else { return nil }
        let canonical = canonicalIPv6(addr)
        if link {
            guard !interfaceName.isEmpty else { return nil }
            if let zone { return zone == interfaceName ? canonical + "%" + zone : nil }
            return canonical + "%" + interfaceName
        }
        guard zone == nil else { return nil }
        return canonical
    }

    /// Numeric LAN-literal shape only (no DNS, no interface binding): a zone
    /// is accepted only on link-local IPv6 with a non-empty scope. Names
    /// (including "localhost") never validate. NUL always rejects.
    static func isLocalLiteral(_ host: String, allowLoopback: Bool) -> Bool {
        guard !hasNUL(host) else { return false }
        guard let (bare, zone) = splitZone(host) else { return false }
        guard !isVPNAddress(bare) else { return false }
        if parseIPv4(bare) != nil {
            guard zone == nil else { return false }
            return isPrivateIPv4(bare, allowLoopback: allowLoopback)
        }
        var addr = in6_addr()
        guard bare.withCString({ inet_pton(AF_INET6, $0, &addr) }) == 1 else { return false }
        if isLinkLocalIPv6(addr) {
            if zone != nil { return !(zone ?? "").isEmpty }
            return true
        }
        guard zone == nil else { return false }
        return isUniqueLocalIPv6(addr) || (allowLoopback && isLoopbackIPv6(addr))
    }

    static func validLinkLiteral(_ host: String, port: Int, allowLoopback: Bool) -> Bool {
        guard (1...65535).contains(port), !hasNUL(host) else { return false }
        return isLocalLiteral(host, allowLoopback: allowLoopback)
    }

    static func isLocalName(_ host: String, allowLoopback: Bool) -> Bool {
        let lower = host.lowercased()
        return lower.hasSuffix(".local") || lower.hasSuffix(".local.")
            || (allowLoopback && (lower == "localhost" || lower == "localhost."))
    }

    /// Pure candidate selection over fixtures. No DNS, no sockets, no
    /// Bonjour. Each advertisement must: exact service type, local. domain,
    /// wifi/wired interface with a non-empty observed name, valid port, a
    /// normalized LAN literal hint scoped to that interface, an unambiguous
    /// non-plain door, and a tag matching exactly one valid saved record
    /// (non-blank name). NUL in any string field rejects the row. Results
    /// are deduplicated on the structured dial target (macID + peer + canonical
    /// hostHint + port + interfaceName) so alternate IPv6 spellings or
    /// Bonjour renames never crowd the cap; serviceName stays
    /// presentation-only. The advertisement never supplies trust.
    static func select(advertisements: [LANAdvertisement],
                       saved: [PairedMac],
                       allowLoopback: Bool = false) -> [LANMatchedCandidate] {
        var out: [LANMatchedCandidate] = []
        var seen = Set<String>()
        for advert in advertisements {
            guard out.count < maxCandidates else { break }
            guard !hasNUL(advert.serviceName), !hasNUL(advert.hostLiteral),
                  !hasNUL(advert.interfaceName), !hasNUL(advert.serviceType),
                  !hasNUL(advert.domain) else { continue }
            guard advert.serviceType == serviceType else { continue }
            let domain = advert.domain.lowercased()
            guard domain == "local." || domain == "local" else { continue }
            guard !advert.serviceName.isEmpty else { continue }
            guard advert.interfaceKind == "wifi" || advert.interfaceKind == "wiredEthernet",
                  !advert.interfaceName.isEmpty,
                  (1...65535).contains(advert.port) else { continue }
            guard let normalized = normalizedLinkLiteral(advert.hostLiteral,
                                                         interfaceName: advert.interfaceName,
                                                         allowLoopback: allowLoopback) else { continue }
            guard let doorValue = door(advert.txt), doorValue != .plain else { continue }
            guard let tagValue = tag(advert.txt) else { continue }
            guard let match = matchSaved(tag: tagValue, in: saved) else { continue }
            let candidate = LANMatchedCandidate(peer: match.peer, macID: match.macID, name: match.name,
                                               serviceName: advert.serviceName, hostHint: normalized,
                                               port: advert.port, interfaceName: advert.interfaceName,
                                               door: doorValue)
            let key = [candidate.macID, candidate.peer, candidate.hostHint.lowercased(), String(candidate.port),
                       candidate.interfaceName].joined(separator: "|")
            guard seen.insert(key).inserted else { continue }
            out.append(candidate)
        }
        return out
    }

    /// The single valid saved record whose recognitionKey made this tag,
    /// else nil. Zero or two-plus matches yield nil (ambiguous tags never
    /// dial). Records need a non-blank display name as well as a valid
    /// peer/derived MacID/pin/key.
    static func matchSaved(tag: String, in saved: [PairedMac]) -> PairedMac? {
        var hit: PairedMac?
        var count = 0
        for mac in saved {
            guard PairedMacs.isValid(mac),
                  !mac.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let key = Base64URL.decode(mac.recognitionKey), key.count == 32,
                  LANRecognitionTag.matches(tag, recognitionKey: key) else { continue }
            count += 1
            if count > 1 { return nil }
            hit = mac
        }
        return hit
    }

    // MARK: - IPv6 canonical text (no resolver)

    /// Compressed lowercase IPv6 text from parsed bytes (RFC 5952-style:
    /// longest zero run >= 2 compressed to "::", first run wins). Two
    /// spellings of one address canonicalize identically, so dedup keys stay
    /// stable. inet_pton already rejected malformed input; this only formats.
    static func canonicalIPv6(_ addr: in6_addr) -> String {
        withUnsafeBytes(of: addr) { bytes -> String in
            let groups = (0..<8).map { (Int(bytes[2 * $0]) << 8) | Int(bytes[2 * $0 + 1]) }
            var bestStart = -1
            var bestLen = 0
            var curStart = -1
            var curLen = 0
            for i in 0...8 {
                let zero = i < 8 && groups[i] == 0
                if zero {
                    if curStart < 0 { curStart = i; curLen = 1 } else { curLen += 1 }
                } else {
                    if curLen > bestLen { bestStart = curStart; bestLen = curLen }
                    curStart = -1; curLen = 0
                }
            }
            if bestLen < 2 { return groups.map { String($0, radix: 16) }.joined(separator: ":") }
            if bestLen == 8 { return "::" }
            let head = (0..<bestStart).map { String(groups[$0], radix: 16) }.joined(separator: ":")
            let tail = ((bestStart + bestLen)..<8).map { String(groups[$0], radix: 16) }.joined(separator: ":")
            if bestStart == 0 { return "::" + tail }
            if tail.isEmpty { return head + "::" }
            return head + "::" + tail
        }
    }

    // MARK: - IPv4 (strict, DNS-free)

    /// Four ASCII-digit parts, no signs, no hex, no leading zeros (beyond a
    /// lone "0"), each 0...255. Rejects "+1", "-1", "0x..", "01", empty and
    /// overlong parts.
    static func parseIPv4(_ host: String) -> [UInt8]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var out: [UInt8] = []
        for part in parts {
            guard !part.isEmpty, part.count <= 3,
                  part.allSatisfy({ $0.isASCII && $0.isNumber }),
                  (part.count == 1 || part.first != "0"),
                  let n = Int(part), (0...255).contains(n) else { return nil }
            out.append(UInt8(n))
        }
        return out
    }
}
