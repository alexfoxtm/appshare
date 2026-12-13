import Darwin
import Foundation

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

    /// Redacted for logs and diagnostics: only the shape, never an address.
    var description: String {
        "HomePathObservation(kind: \(kind.rawValue), interface: \(interface), addresses: \(localAddress == nil && peerAddress == nil ? "none" : "present"))"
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

/// Process-wide record of the path in use. One lock, one latest record; a
/// token makes close clear only its own record, so a late close cannot erase a
/// newer connection's path.
enum HomePathStatus {
    private static let lock = NSLock()
    private static var sequence: UInt64 = 0
    private static var active: (token: UInt64, observation: HomePathObservation)?

    @discardableResult
    static func begin(_ observation: HomePathObservation) -> UInt64 {
        lock.withLock {
            sequence &+= 1
            active = (sequence, observation)
            return sequence
        }
    }

    static func clear(_ token: UInt64) {
        lock.withLock {
            if active?.token == token { active = nil }
        }
    }

    /// The safe status projection. A record from a retired engine generation
    /// is reported stale and carries no address; otherwise addresses survive
    /// only for the local path actually in use.
    static func payload(currentGeneration: UInt64) -> [String: Any]? {
        let record = lock.withLock { active }
        guard let record else { return nil }
        let observation = record.observation
        let stale = observation.generation != currentGeneration
        var out: [String: Any] = [
            "kind": observation.kind.rawValue,
            "interface": observation.interface,
            "stale": stale,
        ]
        if observation.kind == .local && !stale {
            if let local = observation.localAddress { out["localAddress"] = local }
            if let peer = observation.peerAddress { out["peerAddress"] = peer }
        }
        return out
    }

    /// Proof-only reset between synthetic cases.
    static func resetForProof() {
        lock.withLock { active = nil }
    }
}
