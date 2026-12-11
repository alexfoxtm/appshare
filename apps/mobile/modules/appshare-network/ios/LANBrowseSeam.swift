import Foundation

// AppShare 0.7 native LAN browse/resolve seam, R1/3: bounded, cancelable,
// inert adapter over the platform Bonjour callbacks.
//
// No live browse, resolve, dial, or route activation on this machine. Every
// entry point is pure over caller-supplied synthetic events; the future live
// layer feeds it from NWBrowser/DNSService and must keep every check below.
// Pins, fingerprints, and recognition keys never cross to JS; TXT, names,
// and addresses prove nothing until the later verified pin/ALPN/hello dial
// re-reads the saved record, pins its fingerprint on ALPN appshare/1, binds
// the socket to the reporting interface, and sends kind 23 hello first
// (viewerModes 1, no mirrorAutomaticControl).
//
// Ported boundaries from the pinned host 612a9efd (Apache-2.0):
// - vendor/sill/Sources/StreamProtocol/RemoteConnector.swift BonjourRoute +
//   resolve(): wifi/wiredEthernet only, local. domain, interface-bound
//   resolve (if_nametoindex + ForceMulticast), numeric-only literals via
//   getnameinfo(NI_NUMERICHOST), checked link literals.
// - vendor/sill/Sources/StreamProtocol/RemoteDialPolicy.swift:
//   resolveLinkRoutes batch timeout 3 s, wholeDial 20 s, LinkAddressBatch
//   dedup, literal-only dial, on-link route still to prove.
// - vendor/sill-android/.../Discovery.kt: SERVICE_TYPE "_appshare._tcp",
//   door/tag read, address pick (IPv4, then non-link-local IPv6, then
//   scoped link-local), decimal TXT-escape unescape, single-slot resolve
//   below API 34 with a 250 ms retry on FAILURE_ALREADY_ACTIVE.
//
// Platform lossiness (documented, not fixed here — no platform API exposes
// the collapsed bytes):
// - Apple NWTXTRecord / DNSService TXT surfaces as [String: String].
//   Identical duplicate wire keys ("r" twice) collapse before this seam
//   sees them; whichever copy the stack keeps is the copy that gets
//   tag-checked (fails closed on mismatch). Case-variant duplicates ("r" vs
//   "R") both survive as distinct dictionary keys on current OS versions,
//   so the seam still rejects the row as ambiguous. The live layer MUST NOT
//   pre-fold TXT keys case-insensitively: that would hide the r/R ambiguity
//   the selector rejects. Keep occurrence counts where the resolving API
//   exposes them and reject ambiguity where detectable.
// - Android NsdManager attributes have the same shape; see LanBrowseSeam.kt.
//
// API floor / wait / tag limits (real platform behavior, offline here):
// - Apple floor: Network.framework NWBrowser/NWConnection (iOS 12+); this
//   pod targets iOS 17. The reference resolve path uses DNSServiceResolve +
//   DNSServiceGetAddrInfo with kDNSServiceFlagsForceMulticast on the
//   advertising interface index, polled to a per-route deadline (3 s batch,
//   20 s whole dial, 1 s stagger).
// - Android floor: discoverServices + ResolveListener since API 16;
//   registerServiceInfoCallback + hostAddresses since API 34. Below 34 one
//   resolve slot is serialized with a 250 ms retry on FAILURE_ALREADY_ACTIVE.
// - Tag: 12-byte recognition tag (6-byte nonce || 6-byte HMAC, base64url).
//   Replayable hint, rotated at each Mac registration. Never authentication.
// - Zone proof: link-local numerics are meaningless without scope. This seam
//   requires the observed interface name (non-empty) and binds the zone to
//   it; an absent zone is materialized from the observed interface. No
//   stand-in interface is ever chosen: a missing/unknown interface rejects
//   the endpoint. On-link egress is still unproven here.
//
// Ownership: this file + LANDiscoverySeam (+ proof) only. No edits to the
// pairing presenter, Mirror socket, session dialer, JS, or app config.
// Result types are native-only (never returned to JS).

/// Observed interface/network identity. Empty name or unknown kind rejects.
struct LANInterfaceIdentity: Equatable {
    /// OS interface name as reported (en0, etc.).
    var name: String
    /// "wifi" or "wiredEthernet" — the only kinds that can carry a LAN route.
    var kind: String
    /// Interface index (if_nametoindex) when the caller knows it; proof only.
    var interfaceIndex: UInt32?
    init(name: String, kind: String, interfaceIndex: UInt32? = nil) {
        self.name = name; self.kind = kind; self.interfaceIndex = interfaceIndex
    }
}

/// One raw TXT entry as the platform delivered it (case preserved).
struct LANTXTEntry: Equatable {
    var key: String
    /// "" models a bare/valueless p as the platform surfaces it.
    var value: String
}

/// A resolved numeric endpoint with its observed interface (no trust yet).
struct LANResolvedEndpoint: Equatable {
    var serviceName: String
    /// Numeric literal, no brackets; link-local keeps "%iface" after normalize.
    var hostLiteral: String
    var port: Int
    var iface: LANInterfaceIdentity
    var txtEntries: [LANTXTEntry]
    /// Lossy platform dictionary path. The raw entry list above is
    /// authoritative when non-empty.
    var txtMap: [String: String]
    init(serviceName: String, hostLiteral: String, port: Int, iface: LANInterfaceIdentity,
         txtEntries: [LANTXTEntry] = [], txtMap: [String: String] = [:]) {
        self.serviceName = serviceName; self.hostLiteral = hostLiteral
        self.port = port; self.iface = iface
        self.txtEntries = txtEntries; self.txtMap = txtMap
    }
}

/// A normalized browse hit: canonical hint + observed interface + TXT hint.
struct LANBrowseHit: Equatable {
    var serviceName: String
    /// Canonical scoped literal (IPv6 compressed lowercase).
    var hostHint: String
    var port: Int
    var interfaceName: String
    var interfaceKind: String
    var door: LANDoor
    var tag: String
}

/// Minimal native-only target for the later saved-pin recheck + bound dial.
/// No pin, no key, no fallback: plain doors, names, and embedded peer IDs
/// never validate here.
struct LANBoundDialTarget: Equatable {
    var macID: String
    var peer: String
    var name: String
    var serviceName: String
    var hostHint: String
    var port: Int
    var interfaceName: String
    var interfaceKind: String
    var door: LANDoor
    /// Preserved local route marker: the future dial binds to interfaceName
    /// and proves on-link egress; it never falls back to plain/name/embedded.
    var route: String
}

enum LANBrowseSeam {
    static let serviceType = LANDiscoverySeam.serviceType
    static let sessionALPN = LANDiscoverySeam.sessionALPN
    static let maxEndpoints = LANDiscoverySeam.maxCandidates
    /// Resolve batch budget the reference dial honors (RemoteDialPolicy).
    static let resolveTimeoutSeconds = 3.0
    /// Whole-dial budget the reference dial honors.
    static let wholeDialSeconds = 20.0

    static func isWifiOrWired(_ kind: String) -> Bool {
        kind == "wifi" || kind == "wiredEthernet"
    }

    /// Map a Network.framework interface type name to the seam kind.
    /// Unknown kinds (cellular, loopback, other) return nil and reject.
    /// The live layer passes NWInterface.type raw values ("wifi",
    /// "wiredEthernet") through here; anything else is not a LAN route.
    static func interfaceKind(forNWType typeName: String) -> String? {
        isWifiOrWired(typeName) ? typeName : nil
    }

    /// Door over a raw entry list: preserves occurrence counts, so a
    /// case-variant p/P pair rejects even when a Map would keep both keys
    /// visible. NUL in any key/value rejects.
    static func door(from entries: [LANTXTEntry]) -> LANDoor? {
        guard !entries.contains(where: { LANDiscoverySeam.hasNUL($0.key) || LANDiscoverySeam.hasNUL($0.value) }) else { return nil }
        let values = entries.filter { $0.key.lowercased() == "p" }.map { $0.value }
        guard values.count <= 1 else { return nil }
        guard let value = values.first else { return .plain }
        return value == "0" ? .open : .pairingRequired
    }

    /// Tag over a raw entry list (same ambiguity/NUL rules as door).
    static func tag(from entries: [LANTXTEntry]) -> String? {
        guard !entries.contains(where: { LANDiscoverySeam.hasNUL($0.key) || LANDiscoverySeam.hasNUL($0.value) }) else { return nil }
        let values = entries.filter { $0.key.lowercased() == "r" }.map { $0.value }
        guard values.count == 1, !values[0].isEmpty else { return nil }
        return values[0]
    }

    /// Effective door/tag: raw entries win when present (occurrence-count
    /// path); otherwise the lossy Map path.
    static func door(for endpoint: LANResolvedEndpoint) -> LANDoor? {
        endpoint.txtEntries.isEmpty ? LANDiscoverySeam.door(endpoint.txtMap) : door(from: endpoint.txtEntries)
    }

    static func tag(for endpoint: LANResolvedEndpoint) -> String? {
        endpoint.txtEntries.isEmpty ? LANDiscoverySeam.tag(endpoint.txtMap) : tag(from: endpoint.txtEntries)
    }

    /// Numeric address pick from one resolved service: IPv4 first, then
    /// non-link-local IPv6, then link-local IPv6 with its scope. Names never
    /// pass; resolution never runs. Returns the literal to feed normalize.
    static func pickNumericHost(_ candidates: [String]) -> String? {
        for raw in candidates {
            let bare = String(raw.split(separator: "%", maxSplits: 1).first ?? Substring(raw))
            if LANDiscoverySeam.parseIPv4(bare) != nil { return raw }
        }
        for raw in candidates {
            let bare = String(raw.split(separator: "%", maxSplits: 1).first ?? Substring(raw))
            guard bare.contains(":") else { continue }
            var addr = in6_addr()
            guard bare.withCString({ inet_pton(AF_INET6, $0, &addr) }) == 1,
                  !LANDiscoverySeam.isLinkLocalIPv6(addr) else { continue }
            return raw
        }
        for raw in candidates {
            let bare = String(raw.split(separator: "%", maxSplits: 1).first ?? Substring(raw))
            guard bare.contains(":") else { continue }
            var addr = in6_addr()
            guard bare.withCString({ inet_pton(AF_INET6, $0, &addr) }) == 1 else { continue }
            return raw
        }
        return nil
    }

    /// Normalize one resolved endpoint: exact service/domain, numeric
    /// literal, observed wifi/wired interface (no stand-in), valid port,
    /// non-plain door, single tag. Returns the inert browse hit; matching to
    /// saved records stays in LANDiscoverySeam.matchSaved.
    static func normalizeEndpoint(_ endpoint: LANResolvedEndpoint,
                                  expectedServiceType: String = serviceType,
                                  domain: String = "local.") -> LANBrowseHit? {
        guard !LANDiscoverySeam.hasNUL(endpoint.serviceName),
              !LANDiscoverySeam.hasNUL(endpoint.hostLiteral),
              !LANDiscoverySeam.hasNUL(endpoint.iface.name) else { return nil }
        guard !endpoint.serviceName.isEmpty else { return nil }
        guard expectedServiceType == serviceType else { return nil }
        let d = domain.lowercased()
        guard d == "local." || d == "local" else { return nil }
        guard isWifiOrWired(endpoint.iface.kind), !endpoint.iface.name.isEmpty else { return nil }
        guard (1...65535).contains(endpoint.port), !endpoint.hostLiteral.isEmpty else { return nil }
        guard let normalized = LANDiscoverySeam.normalizedLinkLiteral(endpoint.hostLiteral,
                                                                      interfaceName: endpoint.iface.name,
                                                                      allowLoopback: false) else { return nil }
        guard let doorValue = door(for: endpoint), doorValue != .plain else { return nil }
        guard let tagValue = tag(for: endpoint) else { return nil }
        return LANBrowseHit(serviceName: endpoint.serviceName, hostHint: normalized,
                            port: endpoint.port, interfaceName: endpoint.iface.name,
                            interfaceKind: endpoint.iface.kind, door: doorValue, tag: tagValue)
    }

    /// Bind one browse hit to exactly one complete saved record. The caller
    /// passes the current store snapshot at dial time; the advertisement
    /// never supplies the pin. Null on zero/ambiguous matches, damaged
    /// records, or blank names.
    static func bindToSaved(_ hit: LANBrowseHit, saved: [PairedMac]) -> LANBoundDialTarget? {
        guard let match = LANDiscoverySeam.matchSaved(tag: hit.tag, in: saved) else { return nil }
        return LANBoundDialTarget(macID: match.macID, peer: match.peer, name: match.name,
                                  serviceName: hit.serviceName, hostHint: hit.hostHint,
                                  port: hit.port, interfaceName: hit.interfaceName,
                                  interfaceKind: hit.interfaceKind, door: hit.door, route: "local")
    }

    /// Bounded, cancelable browse session over synthetic events. No
    /// NWBrowser calls: the future live layer feeds found/lost/resolved and
    /// honors close(). Generation retires stale callbacks; close() drops
    /// everything after it. At most maxEndpoints normalized hits are kept;
    /// repeats collapse on the canonical dial key (serviceName stays
    /// presentation-only).
    final class BrowseSession {
        let maxEndpoints: Int
        private(set) var generation = 0
        private(set) var closed = false
        private var endpoints: [String: LANResolvedEndpoint] = [:]

        init(maxEndpoints: Int = LANBrowseSeam.maxEndpoints) { self.maxEndpoints = maxEndpoints }

        /// Start (or restart) browsing: retires prior callbacks, clears state.
        @discardableResult
        func start() -> Int {
            generation += 1
            endpoints.removeAll()
            closed = false
            return generation
        }

        /// A fresh search retires callbacks from the old browser.
        @discardableResult
        func restart() -> Int { start() }

        /// Stop discovery. Later callbacks for any generation do nothing.
        func close() {
            closed = true
            endpoints.removeAll()
        }

        func cancel() { close() }

        @discardableResult
        func onFound(generation gen: Int, endpoint: LANResolvedEndpoint) -> Bool {
            guard !closed, gen == generation, !endpoint.serviceName.isEmpty else { return false }
            endpoints[endpoint.serviceName] = endpoint
            return true
        }

        @discardableResult
        func onLost(generation gen: Int, serviceName: String) -> Bool {
            guard !closed, gen == generation else { return false }
            return endpoints.removeValue(forKey: serviceName) != nil
        }

        @discardableResult
        func onResolved(generation gen: Int, endpoint: LANResolvedEndpoint) -> Bool {
            guard !closed, gen == generation, !endpoint.serviceName.isEmpty else { return false }
            endpoints[endpoint.serviceName] = endpoint
            return true
        }

        /// Current normalized hits, bounded, deduped on canonical dial key.
        func snapshotHits() -> [LANBrowseHit] {
            guard !closed else { return [] }
            var out: [LANBrowseHit] = []
            var seen = Set<String>()
            for endpoint in endpoints.values {
                guard out.count < maxEndpoints else { break }
                guard let hit = normalizeEndpoint(endpoint) else { continue }
                let key = "\(hit.hostHint.lowercased())|\(hit.port)|\(hit.interfaceName)"
                guard seen.insert(key).inserted else { continue }
                out.append(hit)
            }
            return out
        }

        func pendingCount() -> Int { endpoints.count }
    }
}
