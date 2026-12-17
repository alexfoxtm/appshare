import Darwin
import Foundation

/// One measured sample of the path to the paired Mac.
///
/// `rttMs` is the round trip the session open actually measured, and
/// `sampledAtNanos` is on the monotonic clock so the age never depends on wall
/// time. `transport` is present only when native truly knows it.
struct HomePathSample: Equatable {
    let rttMs: Int
    let transport: String?
    let sampledAtNanos: UInt64
}

/// Facts the embedded engine actually reported for the path in use.
///
/// Every field is optional and nothing is defaulted: an unmeasured peer or an
/// idle account contributes no route, endpoint or address. Values are kept as
/// reported and validated only at projection time. The description redacts
/// every value, like the observation it accompanies.
struct EnginePathFacts: Equatable, CustomStringConvertible {
    var via: String?
    var region: String?
    var tailnetAddress: String?
    var peerEndpoint: String?
    var stale = false

    /// Reads only path keys from one engine status reply. Identity fields
    /// (account, tailnet name, device name) are deliberately not touched.
    static func fromStatus(_ reply: [String: Any]) -> EnginePathFacts {
        var facts = EnginePathFacts()
        facts.stale = reply["stale"] as? Bool == true
        if let info = reply["interface"] as? [String: Any],
           let addresses = info["tailscaleIPs"] as? [String] {
            facts.tailnetAddress = addresses.first
        }
        if let peer = reply["peerStatus"] as? [String: Any] {
            switch peer["path"] as? String {
            case "direct":
                facts.via = "direct"
                facts.peerEndpoint = peer["endpoint"] as? String
            case "relay":
                facts.via = "derp"
                facts.region = peer["relay"] as? String
            default:
                break
            }
        }
        return facts
    }

    var description: String {
        "EnginePathFacts(via: \(via ?? "none"), region: \(region == nil ? "none" : "present"), tailnetAddress: \(tailnetAddress == nil ? "none" : "present"), peerEndpoint: \(peerEndpoint == nil ? "none" : "present"), stale: \(stale))"
    }

    /// The exact route tokens the Settings projection understands.
    static func reportedVia(_ value: String?) -> String? {
        guard let value, value == "direct" || value == "derp" else { return nil }
        return value
    }

    /// A DERP region code: 1...32 lowercase alphanumerics or dashes. `\z`, not
    /// `$`: ICU's `$` also matches before a trailing newline, which the JS
    /// projection refuses.
    static func region(_ value: String?) -> String? {
        guard let value,
              value.range(of: "^[a-z0-9][a-z0-9-]{0,31}\\z", options: .regularExpression) != nil
        else { return nil }
        return value
    }

    /// Strict numeric IPv4/IPv6 literal, exactly the JS bound: a dotted quad
    /// with no leading zero and each octet at most 255, or hex groups with at
    /// most one `::`. No host name, zone, port or embedded IPv4 shorthand.
    static func numericAddress(_ value: String?) -> String? {
        guard let value, !value.isEmpty, value.utf8.count <= 45 else { return nil }
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count == 4, parts.allSatisfy({ asciiDigits($0, maxLength: 3) }) {
            let octets = parts.map { Int($0) ?? 256 }
            let valid = octets.allSatisfy { $0 <= 255 }
                && parts.allSatisfy { $0 == "0" || $0.first != "0" }
            return valid ? value : nil
        }
        guard value.allSatisfy({ asciiHex($0) || $0 == ":" }), value.contains(":") else {
            return nil
        }
        let halves = value.components(separatedBy: "::")
        guard halves.count <= 2 else { return nil }
        let groups = halves.flatMap {
            $0.isEmpty ? [] : $0.split(separator: ":", omittingEmptySubsequences: false)
        }
        guard groups.allSatisfy({ (1...4).contains($0.count) && $0.allSatisfy(asciiHex) }) else {
            return nil
        }
        return halves.count == 1 ? (groups.count == 8 ? value : nil) : (groups.count <= 7 ? value : nil)
    }

    private static func asciiDigits(_ part: Substring, maxLength: Int) -> Bool {
        (1...maxLength).contains(part.count) && part.allSatisfy { $0.isASCII && $0.isNumber }
    }

    private static func asciiHex(_ character: Character) -> Bool {
        guard let ascii = character.asciiValue else { return false }
        return (48...57).contains(ascii) || (65...70).contains(ascii) || (97...102).contains(ascii)
    }

    /// A numeric peer endpoint with an optional port, mirroring the JS bound:
    /// a bracketed IPv6 may carry a port, an unbracketed single colon is
    /// IPv4:port, and a bare multi-colon value is a portless IPv6 literal.
    static func numericEndpoint(_ value: String?) -> String? {
        guard let value, !value.isEmpty, value.utf8.count <= 64 else { return nil }
        if value.hasPrefix("[") {
            guard let close = value.firstIndex(of: "]") else { return nil }
            let host = String(value[value.index(after: value.startIndex)..<close])
            guard numericAddress(host) != nil else { return nil }
            let rest = String(value[value.index(after: close)...])
            if rest.isEmpty { return value }
            guard rest.hasPrefix(":"),
                  rest.dropFirst().range(of: "^[0-9]{1,5}$", options: .regularExpression) != nil,
                  let port = UInt16(rest.dropFirst()), port > 0 else { return nil }
            return value
        }
        let colons = value.reduce(0) { $1 == ":" ? $0 + 1 : $0 }
        if colons == 0 { return numericAddress(value) }
        if colons == 1 {
            guard let split = value.firstIndex(of: ":") else { return nil }
            let host = String(value[..<split])
            let portText = String(value[value.index(after: split)...])
            guard portText.range(of: "^[0-9]{1,5}$", options: .regularExpression) != nil,
                  let port = UInt16(portText), port > 0,
                  host.contains("."), numericAddress(host) != nil else { return nil }
            return value
        }
        return numericAddress(value)
    }
}

/// The exact path record an engine status read was made for: the token and
/// generation it was recorded under, and the overlay peer it dialed.
struct EnginePathOwner: Equatable {
    let token: UInt64
    let generation: UInt64
    let peer: String
}

/// One engine status reply, held together with the record it was read for so
/// projection can re-check that record under the same lock that reads it.
/// A reply is never detached from its owner on the way to Settings.
struct EnginePathReport {
    let status: [String: Any]
    let owner: EnginePathOwner
}

/// One Home Mirror path, recorded at the moment the route decision hands a
/// connection over. Only facts the decision really observed are carried:
/// addresses are LAN literals for the local path, never a name, port, token or
/// overlay address (the overlay is managed by AppShare Network).
struct HomePathObservation: Equatable, CustomStringConvertible {
    enum Kind: String {
        case local
        case overlay
    }

    let kind: Kind
    /// "wifi", "cellular", "ethernet" or "unknown".
    let interface: String
    let localAddress: String?
    let peerAddress: String?
    /// The engine generation the observation belongs to.
    let generation: UInt64
    /// The exact overlay peer this path connected to, from the dial that
    /// succeeded (never a name match). Nil for a LAN path.
    let peer: String?
    /// The measured sample, when the session open produced one.
    var sample: HomePathSample?

    init(kind: Kind, interface: String, localAddress: String?, peerAddress: String?,
         generation: UInt64, peer: String? = nil, sample: HomePathSample? = nil) {
        self.kind = kind
        self.interface = interface
        self.localAddress = localAddress
        self.peerAddress = peerAddress
        self.generation = generation
        self.peer = peer
        self.sample = sample
    }

    /// Redacted for logs and diagnostics: only the shape, never an address
    /// or a peer ID.
    var description: String {
        "HomePathObservation(kind: \(kind.rawValue), interface: \(interface), addresses: \(localAddress == nil && peerAddress == nil ? "none" : "present"), peer: \(peer == nil ? "none" : "present"), sample: \(sample == nil ? "none" : "present"))"
    }

    static func interfaceKind(_ lanKind: String) -> String {
        switch lanKind {
        case "wifi": return "wifi"
        case "wiredEthernet", "ethernet": return "ethernet"
        default: return "unknown"
        }
    }
}

/// Numeric address text for a 4- or 16-byte address. Display only: the result
/// is never logged and never persisted.
enum HomePathAddress {
    static func format(_ data: Data) -> String? {
        let family: Int32
        switch data.count {
        case 4: family = AF_INET
        case 16: family = AF_INET6
        default: return nil
        }
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        return data.withUnsafeBytes { raw -> String? in
            guard let base = raw.baseAddress,
                  inet_ntop(family, base, &buffer, socklen_t(buffer.count)) != nil else { return nil }
            return String(cString: buffer)
        }
    }
}

/// Process-wide record of the path in use. One lock, one latest record; the
/// record is owned by exactly one connection attempt: its token. `begin`
/// replaces the previous record whole (addresses, sample and transport never
/// survive into the next attempt), a token clears or feeds only its own
/// record, and the projection below reads only the record whose generation is
/// still current. A retired record is dropped whole and reads as no record,
/// so Settings shows the active session only, or Unknown — never another
/// attempt's values.
///
/// Measured samples are owned by the same token and accepted only when they
/// are newer than the last one: a late sample from an old route can never feed
/// the new one, and the reported age is clamped so it never regresses.
enum HomePathStatus {
    private struct Record {
        let token: UInt64
        var observation: HomePathObservation
        let generation: UInt64
        var lastSampleAtNanos: UInt64
        var lastAgeMs: UInt64
    }

    private static let lock = NSLock()
    private static var sequence: UInt64 = 0
    private static var active: Record?

    private static func normalizedTransport(_ value: String?) -> String? {
        guard let value, value == "tcp" || value == "udp" else { return nil }
        return value
    }

    @discardableResult
    static func begin(_ observation: HomePathObservation) -> UInt64 {
        lock.withLock {
            sequence &+= 1
            active = Record(
                token: sequence, observation: observation, generation: observation.generation,
                lastSampleAtNanos: observation.sample?.sampledAtNanos ?? 0, lastAgeMs: 0)
            return sequence
        }
    }

    /// Attach one measured sample to exactly `token`. A sample from another
    /// route, or one measured before the accepted sample, is dropped.
    static func noteSample(token: UInt64, rttMs: Int, transport: String?,
                           sampledAtNanos: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        guard rttMs >= 0 else { return }
        lock.withLock {
            guard var record = active, record.token == token else { return }
            guard sampledAtNanos >= record.lastSampleAtNanos else { return }
            record.observation.sample = HomePathSample(
                rttMs: rttMs, transport: normalizedTransport(transport), sampledAtNanos: sampledAtNanos)
            record.lastSampleAtNanos = sampledAtNanos
            record.lastAgeMs = 0
            active = record
        }
    }

    static func clear(_ token: UInt64) {
        lock.withLock {
            if active?.token == token { active = nil }
        }
    }

    /// The overlay peer of the active record, with the exact token and
    /// generation it was recorded under. Nil unless the record is an overlay
    /// path with a peer from a succeeded dial: a LAN record never names one,
    /// so its status request can never ask for overlay facts.
    static func enginePeer() -> EnginePathOwner? {
        lock.withLock {
            guard let record = active,
                  record.observation.kind == .overlay,
                  let peer = record.observation.peer, !peer.isEmpty else { return nil }
            return EnginePathOwner(token: record.token, generation: record.generation, peer: peer)
        }
    }

    /// The safe status projection: the record of the active session only. A
    /// record from a retired engine generation is dropped whole — kind,
    /// interface, addresses and measured sample alike — and reads as no
    /// record, so Settings shows Unknown rather than another attempt's
    /// values. Otherwise addresses survive only for the local path actually
    /// in use, and the sample age is monotonic.
    ///
    /// `engine` is the optional status reply the caller already holds, with
    /// the exact record it was read for. Its path facts are attached only if
    /// that record is still the one projected, checked under this same lock:
    /// a same-generation peer switch or a move to LAN between the read and
    /// the projection retires every fact, so A's endpoint or relay can never
    /// describe B. Only non-stale path keys are read.
    static func payload(currentGeneration: UInt64,
                        nowNanos: UInt64 = DispatchTime.now().uptimeNanoseconds,
                        engine: EnginePathReport? = nil) -> [String: Any]? {
        lock.withLock {
            guard var record = active else { return nil }
            guard record.generation == currentGeneration else { return nil }
            let observation = record.observation
            var out: [String: Any] = [
                "kind": observation.kind.rawValue,
                "interface": observation.interface,
                "stale": false,
            ]
            if observation.kind == .local {
                if let local = observation.localAddress { out["localAddress"] = local }
                if let peer = observation.peerAddress { out["peerAddress"] = peer }
            }
            // Engine facts are additive and validated here, at the boundary
            // that hands them to Settings, against the very record projected
            // in this lock. A reply for a replaced record, a stale read, an
            // unknown route or a malformed value simply contributes no key.
            let facts: EnginePathFacts
            if let engine, record.token == engine.owner.token,
               record.generation == engine.owner.generation,
               observation.kind == .overlay,
               observation.peer == engine.owner.peer {
                facts = EnginePathFacts.fromStatus(engine.status)
            } else {
                facts = EnginePathFacts()
            }
            if !facts.stale {
                let via = EnginePathFacts.reportedVia(facts.via)
                if let via { out["via"] = via }
                if via == "derp", let region = EnginePathFacts.region(facts.region) {
                    out["region"] = region
                }
                if let address = EnginePathFacts.numericAddress(facts.tailnetAddress) {
                    out["tailnetAddress"] = address
                }
                if let endpoint = EnginePathFacts.numericEndpoint(facts.peerEndpoint) {
                    out["peerEndpoint"] = endpoint
                }
            }
            if let sample = observation.sample {
                // Clamp like Kotlin: a sample timestamped after the read
                // clock is age 0, never a wrapped huge value that sticks.
                let elapsed = nowNanos >= sample.sampledAtNanos ? nowNanos - sample.sampledAtNanos : 0
                let age = max(elapsed / 1_000_000, record.lastAgeMs)
                record.lastAgeMs = age
                active = record
                out["rttMs"] = sample.rttMs
                out["sampleAgeMs"] = age
                if let transport = sample.transport { out["transport"] = transport }
            }
            return out
        }
    }

    /// Proof-only reset between synthetic cases.
    static func resetForProof() {
        lock.withLock { active = nil }
    }
}
