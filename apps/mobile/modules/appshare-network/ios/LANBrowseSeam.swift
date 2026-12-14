import Foundation

// AppShare 0.7 native LAN browse/resolve seam, R2/3: bounded, cancelable,
// inert adapter over the platform Bonjour callbacks.
//
// No live browse, resolve, dial, or route activation on this machine. Every
// entry point is pure over caller-supplied synthetic events; the thin
// platform adapter (LANBrowseAdapter.swift) feeds it from NWBrowser/DNSService
// and must keep every check below. Pins, fingerprints, and recognition keys
// never cross to JS; TXT, names, and addresses prove nothing until the later
// verified pin/ALPN/hello dial re-reads the exact saved record, pins its
// fingerprint on ALPN appshare/1, binds the socket to the reporting
// interface, proves on-link egress, and sends kind 23 hello first
// (viewerModes 1, no mirrorAutomaticControl). Trust/pin checks below are the
// downstream seam's duty (pinned LAN TLS writer: LANSessionOpener takes a
// LANMatchedCandidate plus the exact PairedMac with a readSaved() recheck);
// this file only produces inert candidate evidence and never converts labels
// to authority.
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
//   exposes them (DNSService TXT wire bytes in LANBrowseAdapter) and reject
//   ambiguity where detectable.
// - Android NsdManager attributes have the same shape; see LanBrowseSeam.kt.
// - Raw TXT provenance: txtEntries == nil means the platform exposed no raw
//   record (unavailable: the lossy txtMap fallback applies). txtEntries == []
//   means the platform delivered an authoritative empty record (no TXT bytes
//   at all: reads plain door, never a candidate — the map beside it is
//   ignored). The two states are distinct and tested.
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
//   the endpoint, and the production adapter reports the row unavailable
//   when it cannot prove scope. On-link egress is still unproven here.
//
// Ownership: this file + LANBrowseAdapter.swift + LANDiscoverySeam (+ proof)
// only. No edits to the pairing presenter, Mirror socket, session dialer,
// the TLS writer's files, JS, or app config. Result types are native-only
// (never returned to JS). Callbacks must be serialized by the caller
// (single queue); the session itself is not thread-safe.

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
/// serviceType/domain are the OBSERVED advertised values, checked verbatim —
/// never defaulted by the caller. Found-only rows carry an empty hostLiteral
/// and port 0 with resolveId 0; they stay pending until a resolve refreshes
/// them and never normalize.
struct LANResolvedEndpoint: Equatable {
    var serviceName: String
    var serviceType: String
    var domain: String
    /// Numeric literal, no brackets; link-local keeps "%iface" after normalize.
    var hostLiteral: String
    var port: Int
    var iface: LANInterfaceIdentity
    /// Raw TXT entries (case preserved, occurrence-counted), or nil when the
    /// platform exposed no raw record. An empty array is an authoritative
    /// empty record, NOT a fallback to txtMap.
    var txtEntries: [LANTXTEntry]?
    /// Lossy platform dictionary path; used only when txtEntries == nil.
    var txtMap: [String: String]
    /// Per-service/interface resolve token, assigned by the session's
    /// driver: 0 for found-only rows, strictly increasing per key after.
    var resolveId: Int64
    init(serviceName: String, serviceType: String = LANBrowseSeam.serviceType, domain: String = "local.",
         hostLiteral: String, port: Int, iface: LANInterfaceIdentity,
         txtEntries: [LANTXTEntry]? = nil, txtMap: [String: String] = [:], resolveId: Int64 = 0) {
        self.serviceName = serviceName; self.serviceType = serviceType; self.domain = domain
        self.hostLiteral = hostLiteral; self.port = port; self.iface = iface
        self.txtEntries = txtEntries; self.txtMap = txtMap; self.resolveId = resolveId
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

enum LANBrowseSeam {
    static let serviceType = LANDiscoverySeam.serviceType
    static let sessionALPN = LANDiscoverySeam.sessionALPN
    static let maxEndpoints = LANDiscoverySeam.maxCandidates
    /// Ingress bound: at most this many pending rows are retained; the oldest
    /// key is evicted first. Invalid rows count: bounding runs at ingress,
    /// before normalization.
    static let maxPending = 64
    /// Tombstone bound: retained lost-key state stays bounded under churn.
    static let maxTombstones = maxPending * 2
    /// Resolve batch budget the reference dial honors (RemoteDialPolicy).
    static let resolveTimeoutSeconds = 3.0
    /// Whole-dial budget the reference dial honors.
    static let wholeDialSeconds = 20.0

    static func isWifiOrWired(_ kind: String) -> Bool {
        kind == "wifi" || kind == "wiredEthernet"
    }

    /// Whether a platform-reported DNS-SD service type denotes
    /// "_appshare._tcp", tolerating presentation variants (leading/trailing
    /// dots, case). The OBSERVED string stays on the endpoint; only this
    /// predicate decides the match.
    static func isOurServiceType(_ reported: String) -> Bool {
        guard !LANDiscoverySeam.hasNUL(reported) else { return false }
        let trimmed = reported.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !trimmed.isEmpty, trimmed.count <= 64 else { return false }
        return trimmed.lowercased() == serviceType
    }

    /// Pure transport-kind core, unit-testable off device: exactly one of
    /// Wi-Fi/Ethernet, no VPN, no cellular, and the platform's not-VPN
    /// capability. The thin adapter feeds these booleans from live
    /// NWInterface/Network state; this function owns the truth table.
    static func interfaceKindOf(wifi: Bool, ethernet: Bool, vpn: Bool,
                                cellular: Bool, notVPN: Bool) -> String? {
        guard wifi != ethernet else { return nil }
        guard !vpn, !cellular, notVPN else { return nil }
        return wifi ? "wifi" : "wiredEthernet"
    }

    /// Whether a dial candidate, its hint tag, and one exact saved record may
    /// be bound to an observed interface for the downstream opener: the
    /// candidate names the observed interface, its door is not plain, its
    /// peer/macID equal the saved record's, and the tag re-matches that
    /// exact saved record. Freshness (readSaved recheck), pin comparison,
    /// and on-link egress stay with the opener at dial time — this predicate
    /// never authorizes a dial.
    static func ownerMatches(candidate: LANMatchedCandidate, tag: String,
                             saved: PairedMac, interfaceName: String,
                       interfaceIndex: UInt32? = nil) -> Bool {
        guard candidate.interfaceName == interfaceName, !interfaceName.isEmpty else { return false }
        guard candidate.door != .plain else { return false }
        guard candidate.peer == saved.peer, candidate.macID == saved.macID else { return false }
        guard !tag.isEmpty, !LANDiscoverySeam.hasNUL(tag) else { return false }
        if let have = candidate.interfaceIndex, let want = interfaceIndex, have != want { return false }
        return LANDiscoverySeam.matchSaved(tag: tag, in: [saved])?.macID == saved.macID
    }

    /// Map a Network.framework interface type name to the seam kind.
    /// Unknown kinds (cellular, loopback, other) return nil and reject.
    /// The live layer passes NWInterface.type raw values ("wifi",
    /// "wiredEthernet") through here; anything else is not a LAN route.
    /// The OS NWInterface object itself — not this string — is the proof the
    /// downstream opener binds (requiredInterface + index recheck).
    static func interfaceKind(forNWType typeName: String) -> String? {
        isWifiOrWired(typeName) ? typeName : nil
    }

    /// Whether a Home LAN browse is terminally exhausted: the platform can
    /// never yield a lease until the browse is restarted (Android's
    /// Browse.exhausted()). An empty-but-live browse is not exhausted and
    /// still deserves its window. `pathChecked` is false before the first
    /// NWPath update; `hasWifi`/`hasEthernet` are that path's available
    /// interface kinds, so Wi-Fi off with cellular active is exhausted while
    /// wired-only stays live. A denied or failed browse is terminal even when
    /// the path still looks usable.
    static func browseExhausted(browserFailed: Bool, policyDenied: Bool,
                                pathChecked: Bool, hasWifi: Bool, hasEthernet: Bool) -> Bool {
        if policyDenied || browserFailed { return true }
        guard pathChecked else { return false }
        return !hasWifi && !hasEthernet
    }

    /// Door over a raw entry list: preserves occurrence counts, so a
    /// case-variant p/P pair rejects even when a Map would keep both keys
    /// visible. NUL in any key/value rejects. An empty list is an
    /// authoritative empty record and reads plain (never a candidate).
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

    /// Effective door: the raw entry list wins whenever the platform exposed
    /// it. A present-but-rejected raw record (NUL, ambiguity, empty) NEVER
    /// falls back to the Map — rejection is authoritative. The lossy Map
    /// applies only when raw TXT is unavailable (nil), and a lossy Map can
    /// never establish wire uniqueness (documented, not fixed here).
    static func door(for endpoint: LANResolvedEndpoint) -> LANDoor? {
        if let raw = endpoint.txtEntries { return door(from: raw) }
        return LANDiscoverySeam.door(endpoint.txtMap)
    }

    static func tag(for endpoint: LANResolvedEndpoint) -> String? {
        if let raw = endpoint.txtEntries { return tag(from: raw) }
        return LANDiscoverySeam.tag(endpoint.txtMap)
    }

    /// Numeric address pick from one resolved service: IPv4 first, then
    /// non-link-local IPv6, then link-local IPv6 with its scope. NUL-bearing
    /// strings never win; names never pass; resolution never runs.
    /// Fail-closed order-only pick: prefer normalizeFirst for the eligible
    /// pick so a leading VPN/public literal cannot mask a usable address.
    static func pickNumericHost(_ candidates: [String]) -> String? {
        for raw in candidates {
            guard !LANDiscoverySeam.hasNUL(raw) else { continue }
            let bare = String(raw.split(separator: "%", maxSplits: 1).first ?? Substring(raw))
            guard !LANDiscoverySeam.hasNUL(bare) else { continue }
            if LANDiscoverySeam.parseIPv4(bare) != nil { return raw }
        }
        for raw in candidates {
            guard !LANDiscoverySeam.hasNUL(raw) else { continue }
            let bare = String(raw.split(separator: "%", maxSplits: 1).first ?? Substring(raw))
            guard bare.contains(":") else { continue }
            var addr = in6_addr()
            guard bare.withCString({ inet_pton(AF_INET6, $0, &addr) }) == 1,
                  !LANDiscoverySeam.isLinkLocalIPv6(addr) else { continue }
            return raw
        }
        for raw in candidates {
            guard !LANDiscoverySeam.hasNUL(raw) else { continue }
            let bare = String(raw.split(separator: "%", maxSplits: 1).first ?? Substring(raw))
            guard bare.contains(":") else { continue }
            var addr = in6_addr()
            guard bare.withCString({ inet_pton(AF_INET6, $0, &addr) }) == 1 else { continue }
            return raw
        }
        return nil
    }

    /// Only normalized on-link answers participate. Keep the first of each
    /// family in DNS order, even when a preferred answer arrived early.
    static func normalizeFirst(_ hosts: [String], base: LANResolvedEndpoint,
                               isOnLink: (LANBrowseHit) -> Bool) -> (LANResolvedEndpoint, LANBrowseHit)? {
        var ipv4, ula, linkLocal: (LANResolvedEndpoint, LANBrowseHit)?
        for raw in hosts {
            var candidate = base
            candidate.hostLiteral = raw
            guard let hit = normalizeEndpoint(candidate), isOnLink(hit) else { continue }
            if hit.hostHint.contains("%") {
                if linkLocal == nil { linkLocal = (candidate, hit) }
            } else if hit.hostHint.contains(":") {
                if ula == nil { ula = (candidate, hit) }
            } else if ipv4 == nil {
                ipv4 = (candidate, hit)
            }
        }
        return ipv4 ?? ula ?? linkLocal
    }

    /// DNS-SD decimal escapes ("\032" for a space), which some stacks pass
    /// through (612a9efd Discovery.kt unescape, display only: matching keys
    /// on the raw name).
    static func unescapeServiceName(_ name: String) -> String {
        guard name.contains("\\") else { return name }
        var bytes: [UInt8] = []
        var i = name.startIndex
        while i < name.endIndex {
            let c = name[i]
            if c == "\\" {
                // Three decimal digits: the escaped byte (low 8 bits, as the
                // reference ByteArrayOutputStream.write(int) keeps).
                let rest = name[name.index(after: i)...]
                let three = String(rest.prefix(3))
                if three.count == 3, three.allSatisfy({ $0.isNumber }),
                   let n = Int(three) {
                    bytes.append(UInt8(n & 0xFF))
                    i = name.index(i, offsetBy: 4, limitedBy: name.endIndex) ?? name.endIndex
                    continue
                }
                let next = name.index(after: i)
                if next < name.endIndex {
                    bytes.append(contentsOf: String(name[next]).utf8)
                    i = name.index(after: next)
                    continue
                }
            }
            bytes.append(contentsOf: String(c).utf8)
            i = name.index(after: i)
        }
        return String(bytes: bytes, encoding: .utf8) ?? name
    }

    /// Normalize one resolved endpoint: the OBSERVED service type/domain must
    /// match exactly (serviceType verbatim, domain local./local
    /// case-insensitive), plus a numeric literal, an observed wifi/wired
    /// interface (no stand-in), a valid port, a non-plain door and a single
    /// tag. Returns the inert browse hit; matching to saved records stays in
    /// LANDiscoverySeam.matchSaved / snapshotPairedCandidates.
    static func normalizeEndpoint(_ endpoint: LANResolvedEndpoint) -> LANBrowseHit? {
        guard !LANDiscoverySeam.hasNUL(endpoint.serviceName),
              !LANDiscoverySeam.hasNUL(endpoint.serviceType),
              !LANDiscoverySeam.hasNUL(endpoint.domain),
              !LANDiscoverySeam.hasNUL(endpoint.hostLiteral),
              !LANDiscoverySeam.hasNUL(endpoint.iface.name) else { return nil }
        guard !endpoint.serviceName.isEmpty else { return nil }
        guard isOurServiceType(endpoint.serviceType) else { return nil }
        let d = endpoint.domain.lowercased()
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

    /// Bounded, cancelable browse session over synthetic events. No
    /// NWBrowser calls: the thin platform adapter (LANBrowseAdapter) feeds
    /// found/lost/resolved and honors close()/onNetworkLoss(). All callbacks
    /// must be serialized by the caller (single queue); the session itself is
    /// not thread-safe.
    ///
    /// - Generation + active fence: events carry the generation returned by
    ///   start(); generation 0 and any stale generation are rejected, as is
    ///   everything after close()/onNetworkLoss() until the next start().
    /// - Keys are per service/interface: one Mac seen on Wi-Fi and wired is
    ///   two rows, and losing one never removes the survivor.
    /// - Lost-service tombstones: onLost records a tombstone per key and
    ///   drops the row plus its pending resolve. A delayed resolve for a
    ///   tombstoned key in the same generation is rejected. A fresh onFound
    ///   for the key clears the tombstone. Tombstones are capped oldest-first.
    /// - Resolve IDs: onResolved requires resolveId > 0, strictly greater
    ///   than the last accepted resolve for that key, AND a currently
    ///   tracked row (found first): resolutions for absent keys are rejected,
    ///   so an evicted key's late resolve can never resurrect it.
    /// - Ingress bound: at most maxPending rows are retained; the oldest key
    ///   is evicted first, before normalization. Eviction clears the key's
    ///   pending resolve and resolve IDs.
    /// - snapshotHits() is diagnostics only. Dial evidence comes from
    ///   snapshotPairedCandidates(), which matches each normalized row
    ///   against exactly one complete saved record BEFORE dedup and the 16
    ///   paired cap, in deterministic insertion order.
    final class BrowseSession {
        let maxEndpoints: Int
        private(set) var generation = 0
        private var active = false
        private(set) var closed = false
        /// Insertion-ordered keys (Dictionary alone has no stable order).
        private var order: [String] = []
        private var endpoints: [String: LANResolvedEndpoint] = [:]
        private var tombstones: [String] = []
        private var tombstoned = Set<String>()
        private var pendingResolves = Set<String>()
        /// Per-key resolve clocks; persist across loss within a generation so
        /// an old resolve cannot win after re-announce. Insertion-ordered
        /// for deterministic oldest-first trimming.
        private var lastResolveId: [String: Int64] = [:]
        private var lastResolveOrder: [String] = []

        init(maxEndpoints: Int = LANBrowseSeam.maxEndpoints) { self.maxEndpoints = maxEndpoints }

        private func key(serviceName: String, interfaceName: String) -> String {
            serviceName + "\u{1F}" + interfaceName
        }

        private func isActive() -> Bool { active && !closed }

        /// Whether the key is currently tracked (found, not lost/evicted).
        func isTracked(serviceName: String, interfaceName: String) -> Bool {
            endpoints[key(serviceName: serviceName, interfaceName: interfaceName)] != nil
        }

        private func dropKey(_ key: String) {
            order.removeAll { $0 == key }
            endpoints.removeValue(forKey: key)
            pendingResolves.remove(key)
            lastResolveId.removeValue(forKey: key)
            lastResolveOrder.removeAll { $0 == key }
        }

        private func plantTombstone(_ key: String) {
            if !tombstoned.contains(key) {
                tombstoned.insert(key)
                tombstones.append(key)
            } else {
                tombstones.removeAll { $0 == key }
                tombstones.append(key)
            }
            while tombstones.count > LANBrowseSeam.maxTombstones, !tombstones.isEmpty {
                tombstoned.remove(tombstones.removeFirst())
            }
        }

        private func boundIngress(key: String) {
            guard endpoints[key] == nil else { return }
            while endpoints.count >= LANBrowseSeam.maxPending, let oldest = order.first {
                dropKey(oldest)
            }
        }

        /// Start (or restart) browsing: retires prior callbacks, clears state.
        @discardableResult
        func start() -> Int {
            generation += 1
            order.removeAll()
            endpoints.removeAll()
            tombstones.removeAll()
            tombstoned.removeAll()
            pendingResolves.removeAll()
            lastResolveId.removeAll()
            lastResolveOrder.removeAll()
            active = true
            closed = false
            return generation
        }

        /// A fresh search retires callbacks from the old browser.
        @discardableResult
        func restart() -> Int { start() }

        /// Stop discovery. Later callbacks for any generation do nothing.
        func close() {
            active = false
            closed = true
            order.removeAll()
            endpoints.removeAll()
            tombstones.removeAll()
            tombstoned.removeAll()
            pendingResolves.removeAll()
            lastResolveId.removeAll()
            lastResolveOrder.removeAll()
        }

        func cancel() { close() }

        /// Network loss/change: cancel all pending, drop rows and resolve
        /// IDs. The live adapter stops platform listeners/deadlines
        /// alongside; a new start() is required to resume.
        func onNetworkLoss() { close() }

        @discardableResult
        func onFound(generation gen: Int, endpoint: LANResolvedEndpoint) -> Bool {
            guard isActive(), gen == generation, !endpoint.serviceName.isEmpty,
                  !endpoint.iface.name.isEmpty else { return false }
            let key = key(serviceName: endpoint.serviceName, interfaceName: endpoint.iface.name)
            boundIngress(key: key)
            tombstoned.remove(key)
            tombstones.removeAll { $0 == key }
            var found = endpoint
            found.resolveId = 0
            if endpoints[key] == nil { order.append(key) }
            endpoints[key] = found
            pendingResolves.insert(key)
            return true
        }

        @discardableResult
        func onLost(generation gen: Int, serviceName: String, interfaceName: String) -> Bool {
            guard isActive(), gen == generation, !serviceName.isEmpty,
                  !interfaceName.isEmpty else { return false }
            let key = key(serviceName: serviceName, interfaceName: interfaceName)
            order.removeAll { $0 == key }
            endpoints.removeValue(forKey: key)
            pendingResolves.remove(key)
            // The resolve clock persists across loss within this generation,
            // so an old resolve cannot win after re-announce. Bounded below.
            while lastResolveOrder.count > LANBrowseSeam.maxTombstones, !lastResolveOrder.isEmpty {
                lastResolveId.removeValue(forKey: lastResolveOrder.removeFirst())
            }
            // Tombstone even an unknown row: a late resolve for it must die.
            plantTombstone(key)
            return true
        }

        @discardableResult
        func onResolved(generation gen: Int, endpoint: LANResolvedEndpoint) -> Bool {
            guard isActive(), gen == generation, !endpoint.serviceName.isEmpty,
                  !endpoint.iface.name.isEmpty, endpoint.resolveId > 0 else { return false }
            let key = key(serviceName: endpoint.serviceName, interfaceName: endpoint.iface.name)
            guard !tombstoned.contains(key) else { return false }
            // No owner was admitted for this key (never found, or evicted):
            // a resolution alone cannot resurrect it.
            guard endpoints[key] != nil else { return false }
            guard endpoint.resolveId > (lastResolveId[key] ?? 0) else { return false }
            boundIngress(key: key)
            if endpoints[key] == nil { order.append(key) }
            endpoints[key] = endpoint
            if lastResolveId[key] == nil { lastResolveOrder.append(key) }
            lastResolveId[key] = endpoint.resolveId
            pendingResolves.remove(key)
            return true
        }

        /// Current normalized hits (diagnostics only: no saved match).
        /// Bounded, deduped on the canonical dial key, deterministic order.
        func snapshotHits() -> [LANBrowseHit] {
            guard isActive() else { return [] }
            var out: [LANBrowseHit] = []
            var seen = Set<String>()
            for key in order {
                guard out.count < maxEndpoints else { break }
                guard let endpoint = endpoints[key],
                      let hit = LANBrowseSeam.normalizeEndpoint(endpoint) else { continue }
                let dkey = "\(hit.hostHint.lowercased())|\(hit.port)|\(hit.interfaceName)"
                guard seen.insert(dkey).inserted else { continue }
                out.append(hit)
            }
            return out
        }

        /// Dial evidence: each normalized row is matched against exactly one
        /// complete saved record (LANDiscoverySeam.matchSaved) BEFORE dedup
        /// and the 16 paired cap, in deterministic insertion order. The
        /// caller pairs each candidate with its exact saved PairedMac and
        /// lets the downstream TLS opener recheck readSaved() + peer/macID +
        /// validity + on-link egress at open. No pin is carried here.
        func snapshotPairedCandidates(saved: [PairedMac]) -> [LANMatchedCandidate] {
            guard isActive() else { return [] }
            var out: [LANMatchedCandidate] = []
            var seen = Set<String>()
            for key in order {
                guard out.count < maxEndpoints else { break }
                guard let endpoint = endpoints[key],
                      let hit = LANBrowseSeam.normalizeEndpoint(endpoint),
                      let match = LANDiscoverySeam.matchSaved(tag: hit.tag, in: saved) else { continue }
                let candidate = LANMatchedCandidate(peer: match.peer, macID: match.macID, name: match.name,
                                                    serviceName: endpoint.serviceName, hostHint: hit.hostHint,
                                                    port: endpoint.port, interfaceName: endpoint.iface.name,
                                                    interfaceIndex: endpoint.iface.interfaceIndex,
                                                    door: hit.door)
                let dkey = "\(match.macID)|\(match.peer)|\(candidate.hostHint.lowercased())|\(candidate.port)|\(candidate.interfaceName)"
                guard seen.insert(dkey).inserted else { continue }
                out.append(candidate)
            }
            return out
        }

        func pendingCount() -> Int { endpoints.count }
    }
}
