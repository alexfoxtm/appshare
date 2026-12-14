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
    /// The measured sample, when the session open produced one.
    var sample: HomePathSample?

    init(kind: Kind, interface: String, localAddress: String?, peerAddress: String?,
         generation: UInt64, sample: HomePathSample? = nil) {
        self.kind = kind
        self.interface = interface
        self.localAddress = localAddress
        self.peerAddress = peerAddress
        self.generation = generation
        self.sample = sample
    }

    /// Redacted for logs and diagnostics: only the shape, never an address.
    var description: String {
        "HomePathObservation(kind: \(kind.rawValue), interface: \(interface), addresses: \(localAddress == nil && peerAddress == nil ? "none" : "present"), sample: \(sample == nil ? "none" : "present"))"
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

    /// The safe status projection: the record of the active session only. A
    /// record from a retired engine generation is dropped whole — kind,
    /// interface, addresses and measured sample alike — and reads as no
    /// record, so Settings shows Unknown rather than another attempt's
    /// values. Otherwise addresses survive only for the local path actually
    /// in use, and the sample age is monotonic.
    static func payload(currentGeneration: UInt64,
                        nowNanos: UInt64 = DispatchTime.now().uptimeNanoseconds) -> [String: Any]? {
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
