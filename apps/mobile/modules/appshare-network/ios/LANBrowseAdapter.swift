import Darwin
import dnssd
import Foundation
import Network

// Thin live Bonjour browse/resolve adapter, R3/3: guarded entry objects over
// the tested LANBrowseSeam event layer. No caller in this slice: nothing in
// the pod instantiates these types, starts a browser, or opens a connection
// here. It exists so the wiring round has exact, SDK-checked platform
// boundaries instead of another claims-only seam.
//
// Live mapping (archived from pinned host 612a9efd, Apache-2.0):
// - discovery: NWBrowser for descriptor .bonjour(type: "_appshare._tcp",
//   domain: "local."); results map per (bound ?? interfaces) exactly like
//   RemoteConnector.BonjourRoute.advertised, keeping only wifi/wiredEthernet
//   interfaces and the local. domain. Repeated start() retires the
//   predecessor browser first; every callback carries its generation and a
//   stale browser can never close a replacement.
// - resolve: interface-bound DNSServiceResolve with
//   kDNSServiceFlagsForceMulticast on if_nametoindex(interface), polled to a
//   per-route deadline, then DNSServiceGetAddrInfo (IPv4+IPv6) on the GENUINE
//   SRV hosttarget — never the display instance name — with getnameinfo
//   NI_NUMERICHOST numerics and the Add-flag gate (removal records never
//   contribute literals). Replies must arrive on the advertising interface
//   index or they are dropped; TXT comes from the resolve reply's wire bytes
//   parsed by LANTxtWire (occurrence-counted, case-preserved, invalid-UTF8
//   preserving occurrence). The RemoteConnector.resolve / resolveHost path,
//   archived here with the wrong-host defect fixed.
// - resolve operations are bounded and cancelable OFF the session queue: at
//   most maxOps concurrent DNS jobs on a dedicated queue, each polling in
//   short slices so cancel lands promptly; loss/eviction/close/network-loss
//   cancels the exact op, and delivery rechecks op identity + generation +
//   tombstones on the session queue before touching the session.
// - address preference and TXT door/tag checks stay in LANBrowseSeam
//   (pickNumericHost order + normalizeFirst eligibility); the adapter feeds
//   raw literals and raw TXT, never decisions.
// - network loss: the owner drives noteNetworkLoss() (from its path
//   monitor), which cancels the browser, all ops, and retires the session;
//   dial-time on-link egress re-proof stays with the downstream TLS opener
//   (LANBoundRoute in LANAuthenticatedSession.swift).
// - browser states, honestly: .waiting keeps rows pending (no failure is
//   reported; local-network restriction also surfaces here — see the T5
//   note below); .failed/.cancelled retires via noteNetworkLoss. A browser
//   that never goes .ready reports no failure either: rows simply never
//   resolve, which fails closed downstream.
//
// T5 app requirement (documented here; app.config.ts is OUTSIDE this
// lane's scope, owned by the app config lane): iOS local-network browsing
// of "_appshare._tcp" requires the Info.plist key NSBonjourServices =
// ["_appshare._tcp"] plus a NSLocalNetworkUsageDescription string. Without
// the services entry, discovery silently yields nothing (often observed as
// a stuck .waiting browser); that is a packaging fact, not a seam defect,
// and no code here can substitute for the entitlement.
//
// Observed data, never labels: rows carry the NWEndpoint.service name/type/
// domain verbatim plus the reporting NWInterface (name/index/type). Resolve
// uses the SRV hosttarget; the kind string is derived from NWInterface.type
// by switch (unknown kinds reject); scope proof is the interface index
// match at resolve time. Any row that cannot prove scope is dropped
// (reported unavailable) — no stand-in interface is ever chosen.
//
// Ownership: this file only. No instantiation, no calls, no activation on
// this machine. The proof exercises only LANTxtWire (pure) and the session;
// this adapter is covered by the iphonesimulator SDK typecheck AND a full
// object compile (which enforces the non-capturing C-callback rule that
// typecheck alone misses).

/// DNSService TXT wire bytes (RFC 6763 §6.1) parsed occurrence-counted.
/// Each entry is <length><characters>; entries split at the first '=' BYTE.
/// Keys/values keep their case and duplicates keep their order. Undecodable
/// bytes decode lossily (U+FFFD) WITHOUT losing the entry, so a duplicate
/// reserved key with an undecodable value still counts toward ambiguity and
/// NUL still rejects downstream.
enum LANTxtWire {
    /// Parse TXT wire bytes. Empty input is an authoritative empty record.
    /// Nil on truncation (corrupt: the caller drops the resolve — a corrupt
    /// record never falls back to any map).
    static func parse(_ data: Data) -> [LANTXTEntry]? {
        var out: [LANTXTEntry] = []
        var i = data.startIndex
        while i < data.endIndex {
            let length = Int(data[i])
            i = data.index(after: i)
            guard let end = data.index(i, offsetBy: length, limitedBy: data.endIndex),
                  end <= data.endIndex else { return nil }
            let raw = data[i..<end]
            i = end
            if let eq = raw.firstIndex(of: 0x3D) {
                out.append(LANTXTEntry(key: String(decoding: raw[..<eq], as: UTF8.self),
                                       value: String(decoding: raw[raw.index(after: eq)...], as: UTF8.self)))
            } else {
                out.append(LANTXTEntry(key: String(decoding: raw, as: UTF8.self), value: ""))
            }
        }
        return out
    }
}

/// One advertised row with its reporting interface (both observed).
struct LANBrowseRow {
    var serviceName: String
    var serviceType: String
    var domain: String
    var interface: NWInterface
}

/// Cancellable handoff owner for T4's verified dial: the exact selected
/// saved record plus the observed OS interface (handle, name, index) at
/// bind time, with a thread-safe current token. The opener rechecks
/// owner.current() (generation alive, interface still observed,
/// readSaved() still equal) plus the full pin and on-link egress before
/// any byte. This object never dials.
struct LANBrowseOwner {
    var candidate: LANMatchedCandidate
    var tag: String
    var saved: PairedMac
    var interface: NWInterface
    var generation: Int
    var isCurrent: () -> Bool

    /// Revalidate route + generation + owner without touching the network.
    func current() -> Bool {
        isCurrent()
    }
}

/// Interface-bound archived resolver (RemoteConnector.resolve/resolveHost,
/// with the R2 wrong-host defect fixed: the SRV hosttarget, not the display
/// instance name, drives GetAddrInfo). All entry points are synchronous with
/// caller deadlines and cancellation, and perform no dialing: numeric
/// literals only, interface-index checked, Add-flag gated.
enum LANDNSResolve {
    /// Resolve the service target on the advertising interface: the GENUINE
    /// SRV hosttarget plus port plus raw TXT wire bytes. Nil when
    /// unresolvable, off-interface, cancelled, past the deadline, or
    /// otherwise unprovable (the row is then unavailable).
    static func resolveTarget(name: String, type: String, domain: String,
                              interfaceIndex: UInt32,
                              isCancelled: () -> Bool,
                              deadline: Double) -> (host: String, port: UInt16, txt: Data)? {
        guard interfaceIndex != 0 else { return nil }
        final class Box {
            let expected: UInt32
            var host: String?
            var port: UInt16 = 0
            var txt = Data()
            var complete = false
            init(expected: UInt32) { self.expected = expected }
        }
        let box = Box(expected: interfaceIndex)
        let context = Unmanaged.passUnretained(box).toOpaque()
        let flags = DNSServiceFlags(kDNSServiceFlagsForceMulticast)
        var service: DNSServiceRef?
        let status = DNSServiceResolve(&service, flags, interfaceIndex,
                                       name, type, domain, { _, _, interface, error, _, hosttarget, port, txtLen, txtRecord, raw in
            guard let raw else { return }
            let reply = Unmanaged<Box>.fromOpaque(raw).takeUnretainedValue()
            guard error == kDNSServiceErr_NoError, interface == reply.expected,
                  let hosttarget, port != 0 else { return }
            reply.host = String(cString: hosttarget)
            reply.port = UInt16(bigEndian: port)
            if let txtRecord, txtLen > 0 {
                reply.txt = Data(bytes: txtRecord, count: Int(txtLen))
            }
            reply.complete = true
        }, context)
        receive(service, status: status, isDone: { box.complete }, isCancelled: isCancelled, deadline: deadline)
        guard box.complete, let host = box.host, !host.isEmpty, box.port > 0 else { return nil }
        return (host, box.port, box.txt)
    }

    /// Numeric host literals for a resolved SRV target, interface-checked.
    /// Mirrors resolveHost: Add-flag records only (removals never contribute
    /// literals), getnameinfo NI_NUMERICHOST, deduplicated, batch-complete
    /// when MoreComing clears.
    static func numericHosts(target: String,
                             interfaceIndex: UInt32,
                             isCancelled: () -> Bool,
                             deadline: Double) -> [String] {
        guard interfaceIndex != 0, !target.isEmpty else { return [] }
        final class Box {
            let expected: UInt32
            var hosts: [String] = []
            var complete = false
            init(expected: UInt32) { self.expected = expected }
        }
        let box = Box(expected: interfaceIndex)
        let context = Unmanaged.passUnretained(box).toOpaque()
        var lookup: DNSServiceRef?
        let status = DNSServiceGetAddrInfo(
            &lookup,
            DNSServiceFlags(kDNSServiceFlagsForceMulticast),
            interfaceIndex,
            DNSServiceProtocol(kDNSServiceProtocol_IPv4 | kDNSServiceProtocol_IPv6),
            target, { _, flags, interface, error, _, address, _, raw in
                guard let raw else { return }
                let reply = Unmanaged<Box>.fromOpaque(raw).takeUnretainedValue()
                guard interface == reply.expected else { return }
                if error == kDNSServiceErr_NoError, let address,
                   (flags & kDNSServiceFlagsAdd) != 0 {
                    var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(address, socklen_t(address.pointee.sa_len),
                                   &name, socklen_t(name.count), nil, 0,
                                   NI_NUMERICHOST) == 0 {
                        let literal = String(cString: name)
                        if !reply.hosts.contains(literal) {
                            reply.hosts.append(literal)
                        }
                    }
                }
                reply.complete = (flags & kDNSServiceFlagsMoreComing) == 0
            }, context)
        receive(lookup, status: status, isDone: { box.complete }, isCancelled: isCancelled, deadline: deadline)
        return box.hosts
    }

    private static func receive(_ ref: DNSServiceRef?, status: DNSServiceErrorType,
                                isDone: () -> Bool, isCancelled: () -> Bool,
                                deadline: Double, pollSlice: Double = 0.1) {
        guard status == kDNSServiceErr_NoError, let ref else { return }
        defer { DNSServiceRefDeallocate(ref) }
        while !isDone() && !isCancelled() {
            let left = deadline - ProcessInfo.processInfo.systemUptime
            guard left > 0 else { break }
            var descriptor = pollfd(fd: DNSServiceRefSockFD(ref),
                                    events: Int16(POLLIN), revents: 0)
            guard poll(&descriptor, 1, Int32(min(left, pollSlice) * 1000)) > 0,
                  DNSServiceProcessResult(ref) == kDNSServiceErr_NoError else { break }
        }
    }
}

/// One bounded, cancelable resolve operation. Cancel lands at the next
/// short poll slice; delivery rechecks op identity + generation on the
/// session queue before touching the session.
final class LANResolveOp {
    let key: String
    let generation: Int
    let resolveId: Int64
    private let lock = NSLock()
    private var cancelled = false

    init(key: String, generation: Int, resolveId: Int64) {
        self.key = key; self.generation = generation; self.resolveId = resolveId
    }

    func cancel() { lock.withLock { cancelled = true } }

    var isCancelled: Bool { lock.withLock { cancelled } }
}

/// Live browser source: owns one NWBrowser, feeds a LANBrowseSeam session,
/// resolves per service/interface with incrementing resolve IDs. Construct
/// and start only in the wiring round. Session touches happen on `queue`
/// only; DNS work runs on a bounded concurrent resolve queue and hops back.
final class LANBrowseSource {
    /// Cap on concurrent resolve operations (bounded owner admission).
    static let maxOps = 8
    /// Cap on announced keys for set-diff loss reporting (bounded).
    static let maxAnnounced = 256

    private let session: LANBrowseSeam.BrowseSession
    private let queue: DispatchQueue
    private let resolveQueue = DispatchQueue(label: "dev.appshare.lan-resolve", attributes: .concurrent)
    private var browser: NWBrowser?
    private var generation: Int = -1
    private var nextResolveId: Int64 = 0
    private var closed = false
    /// Keys announced to the session (service + interface), for set-diff
    /// loss reporting when a row disappears from browse results. Capped:
    /// evicting an announced key only loses its loss report (the session
    /// still bounds the row itself); re-announce re-adds it.
    private var announced: [String] = []
    private var announcedSet = Set<String>()
    /// In-flight resolve operations by key (session queue only).
    private var ops: [String: LANResolveOp] = [:]

    init(session: LANBrowseSeam.BrowseSession, queue: DispatchQueue) {
        self.session = session
        self.queue = queue
    }

    /// Start browsing on a fresh session generation, retiring any
    /// predecessor browser/listeners/ops first. Safe to call repeatedly: a
    /// stale generation's callbacks can never touch the session nor close
    /// the replacement. No-op when closed.
    func start() {
        queue.async { [self] in
            guard !closed else { return }
            retireBrowser()
            generation = session.start()
            let gen = generation
            let descriptor = NWBrowser.Descriptor.bonjour(
                type: LANBrowseSeam.serviceType, domain: "local.")
            let parameters = NWParameters()
            parameters.includePeerToPeer = false
            let browser = NWBrowser(for: descriptor, using: parameters)
            self.browser = browser
            browser.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .failed:
                    // Honest failure: retire everything via the owning
                    // generation so a stale browser cannot kill a
                    // replacement.
                    queue.async { [weak self] in
                        guard let self, gen == generation, !closed else { return }
                        noteNetworkLoss()
                    }
                case .cancelled:
                    break
                case .waiting:
                    // Honest pending: no failure is reported and no rows are
                    // dropped. A local-network restriction also surfaces
                    // here — see the T5 NSBonjourServices note above.
                    break
                default:
                    break
                }
            }
            browser.browseResultsChangedHandler = { [weak self] results, _ in
                guard let self else { return }
                queue.async { [weak self] in
                    guard let self, gen == generation, !closed else { return }
                    ingest(results: results, generation: gen)
                }
            }
            browser.start(queue: queue)
        }
    }

    /// Retire predecessor browser/listeners/ops. Session queue only.
    private func retireBrowser() {
        if let browser {
            browser.cancel()
            self.browser = nil
        }
        for op in ops.values { op.cancel() }
        ops.removeAll()
        announced.removeAll()
        announcedSet.removeAll()
    }

    private func announce(_ key: String) {
        guard !announcedSet.contains(key) else { return }
        announcedSet.insert(key)
        announced.append(key)
        while announced.count > LANBrowseSource.maxAnnounced, !announced.isEmpty {
            announcedSet.remove(announced.removeFirst())
        }
    }

    private func unannounce(_ key: String) {
        announcedSet.remove(key)
        announced.removeAll { $0 == key }
    }

    private func ingest(results: Set<NWBrowser.Result>, generation gen: Int) {
        var seen = Set<String>()
        for result in results {
            guard case .service(let name, let type, let domain, let bound) = result.endpoint else { continue }
            let interfaces = bound.map { [$0] } ?? result.interfaces
            for interface in interfaces {
                guard interface.type == .wifi || interface.type == .wiredEthernet else { continue }
                let key = name + "\u{1F}" + interface.name
                seen.insert(key)
                if announcedSet.contains(key) {
                    // Evicted while still advertised: the session dropped the
                    // row under ingress pressure. Re-admit it as a fresh
                    // found instead of suppressing it forever.
                    if !session.isTracked(serviceName: name, interfaceName: interface.name) {
                        unannounce(key)
                        announce(key)
                    } else { continue }
                } else {
                    announce(key)
                }
                let row = LANBrowseRow(serviceName: name, serviceType: type,
                                       domain: domain, interface: interface)
                found(row: row, generation: gen)
            }
        }
        // Set-diff loss: rows announced before but absent now are lost per
        // service/interface; survivors on other interfaces are untouched.
        // Cancel the exact op so its late delivery cannot resurrect the row
        // (the session tombstone is the second fence).
        let lostKeys = announcedSet.subtracting(seen)
        for key in lostKeys {
            unannounce(key)
            if let op = ops.removeValue(forKey: key) { op.cancel() }
            let parts = key.split(separator: "\u{1F}", maxSplits: 1,
                                  omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2 else { continue }
            _ = session.onLost(generation: gen, serviceName: parts[0], interfaceName: parts[1])
        }
    }

    private func found(row: LANBrowseRow, generation gen: Int) {
        let kind: String
        switch row.interface.type {
        case .wifi: kind = "wifi"
        case .wiredEthernet: kind = "wiredEthernet"
        default: return
        }
        let endpoint = LANResolvedEndpoint(
            serviceName: row.serviceName, serviceType: row.serviceType, domain: row.domain,
            hostLiteral: "", port: 0,
            iface: LANInterfaceIdentity(name: row.interface.name, kind: kind,
                                        interfaceIndex: UInt32(row.interface.index)),
            txtEntries: nil, txtMap: [:], resolveId: 0)
        guard session.onFound(generation: gen, endpoint: endpoint) else { return }
        scheduleResolve(row: row, kind: kind, generation: gen)
    }

    private func scheduleResolve(row: LANBrowseRow, kind: String, generation gen: Int) {
        let key = row.serviceName + "\u{1F}" + row.interface.name
        // Bounded owner admission before scheduling: cancel-and-replace any
        // previous op for this key; refuse new keys past the cap (the row
        // stays found-only pending; re-announce reschedules).
        if let old = ops[key] { old.cancel() }
        guard ops.count < LANBrowseSource.maxOps else { return }
        nextResolveId += 1
        let op = LANResolveOp(key: key, generation: gen, resolveId: nextResolveId)
        ops[key] = op
        let sessionQueue = queue
        resolveQueue.async { [self, op] in
            guard !op.isCancelled else { return }
            let index = if_nametoindex(row.interface.name)
            guard index != 0, index == UInt32(row.interface.index), !op.isCancelled else { return }
            let now = ProcessInfo.processInfo.systemUptime
            // SRV hosttarget drives BOTH calls — never the display name.
            guard let target = LANDNSResolve.resolveTarget(
                name: row.serviceName, type: row.serviceType, domain: row.domain,
                interfaceIndex: index,
                isCancelled: { op.isCancelled },
                deadline: now + LANBrowseSeam.resolveTimeoutSeconds) else { return }
            guard !op.isCancelled else { return }
            let hosts = LANDNSResolve.numericHosts(
                target: target.host,
                interfaceIndex: index,
                isCancelled: { op.isCancelled },
                deadline: now + 2 * LANBrowseSeam.resolveTimeoutSeconds)
            // Corrupt TXT (nil) drops the resolve: raw parser rejection
            // never falls back to any map at this layer.
            guard let entries = LANTxtWire.parse(target.txt), !op.isCancelled else { return }
            let endpoint = LANResolvedEndpoint(
                serviceName: row.serviceName, serviceType: row.serviceType, domain: row.domain,
                hostLiteral: "", port: Int(target.port),
                iface: LANInterfaceIdentity(name: row.interface.name, kind: kind,
                                            interfaceIndex: index),
                txtEntries: entries, txtMap: [:], resolveId: op.resolveId)
            guard let (winner, _) = LANBrowseSeam.normalizeFirst(hosts, base: endpoint) else { return }
            var resolved = winner
            resolved.resolveId = op.resolveId
            sessionQueue.async { [self, op, resolved] in
                // Deliver only to the still-current owner: op identity +
                // generation + liveness all rechecked on the session queue.
                guard !closed, op.generation == generation,
                      ops[op.key] === op else { return }
                ops.removeValue(forKey: op.key)
                _ = session.onResolved(generation: op.generation, endpoint: resolved)
            }
        }
    }

    /// Bind one paired candidate to its exact saved record and the observed
    /// NWInterface for T4's verified dial. Null unless the pure predicate
    /// holds on the live interface object (name + index). The owner carries
    /// the exact OS handle plus a thread-safe current token combining the
    /// source generation and the caller's liveness check; freshness, pin,
    /// and egress stay with the opener. Never dials here.
    static func bind(candidate: LANMatchedCandidate, tag: String,
                     saved: PairedMac, interface: NWInterface,
                     generation: Int, isCurrent: @escaping () -> Bool) -> LANBrowseOwner? {
        guard interface.type == .wifi || interface.type == .wiredEthernet else { return nil }
        guard candidate.interfaceName == interface.name else { return nil }
        guard LANBrowseSeam.ownerMatches(candidate: candidate, tag: tag,
                                         saved: saved,
                                         interfaceName: interface.name) else { return nil }
        return LANBrowseOwner(candidate: candidate, tag: tag, saved: saved,
                              interface: interface, generation: generation,
                              isCurrent: isCurrent)
    }

    /// Report one advertised row lost (per service/interface).
    func noteLost(serviceName: String, interfaceName: String) {
        queue.async { [self] in
            guard !closed else { return }
            let key = serviceName + "\u{1F}" + interfaceName
            unannounce(key)
            if let op = ops.removeValue(forKey: key) { op.cancel() }
            _ = session.onLost(generation: generation,
                               serviceName: serviceName, interfaceName: interfaceName)
        }
    }

    /// Stop the browser, cancel all ops, and retire the session.
    func stop() {
        queue.async { [self] in
            closed = true
            retireBrowser()
            session.close()
        }
    }

    /// Network loss/change: cancel the browser and all ops, retire
    /// everything. The owner calls this from its path monitor; dial-time
    /// egress re-proof stays downstream.
    func noteNetworkLoss() {
        queue.async { [self] in
            closed = true
            retireBrowser()
            session.onNetworkLoss()
        }
    }
}
