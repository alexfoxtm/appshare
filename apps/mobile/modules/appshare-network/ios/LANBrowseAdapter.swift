import Darwin
import dnssd
import Foundation
import Network

// Browsing is started only by an explicit native owner. Local-network discovery
// requires the app's Info.plist to declare _appshare._tcp in NSBonjourServices.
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

/// Only LANBrowseSource can issue this authorization from an accepted row.
final class LANRouteLease: @unchecked Sendable {
    let candidate: LANMatchedCandidate
    let saved: PairedMac
    let interface: NWInterface
    let interfaceIndex: UInt32
    let generation: Int
    private let lifetime = LANRouteLifetime()

    fileprivate init(candidate: LANMatchedCandidate, saved: PairedMac,
                     interface: NWInterface, generation: Int) {
        self.candidate = candidate
        self.saved = saved
        self.interface = interface
        self.interfaceIndex = UInt32(interface.index)
        self.generation = generation
    }

    var isCurrent: Bool {
        lifetime.isCurrent && if_nametoindex(interface.name) == interfaceIndex && lifetime.isCurrent
    }

    func observeRevocation(_ close: @escaping @Sendable () -> Void) -> (@Sendable () -> Void)? {
        lifetime.observe(close)
    }

    fileprivate func revoke() { lifetime.revoke() }
}

final class LANRouteLifetime: @unchecked Sendable {
    private let lock = NSLock()
    private var revoked = false
    private var closers: [UUID: @Sendable () -> Void] = [:]

    var isCurrent: Bool { lock.withLock { !revoked } }

    func observe(_ close: @escaping @Sendable () -> Void) -> (@Sendable () -> Void)? {
        let id = UUID()
        guard lock.withLock({
            guard !revoked else { return false }
            closers[id] = close
            return true
        }) else { return nil }
        return { [weak self] in self?.remove(id) }
    }

    private func remove(_ id: UUID) {
        lock.withLock { _ = closers.removeValue(forKey: id) }
    }

    func revoke() {
        let callbacks = lock.withLock {
            revoked = true
            let callbacks = Array(closers.values)
            closers.removeAll()
            return callbacks
        }
        callbacks.forEach { $0() }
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

    /// Return the numeric address set at the end of a complete DNS-SD batch.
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
                if error == kDNSServiceErr_NoError, let address {
                    var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(address, socklen_t(address.pointee.sa_len),
                                   &name, socklen_t(name.count), nil, 0,
                                   NI_NUMERICHOST) == 0 {
                        let literal = String(cString: name)
                        if (flags & kDNSServiceFlagsAdd) == 0 {
                            reply.hosts.removeAll { $0 == literal }
                        } else if !reply.hosts.contains(literal) {
                            reply.hosts.append(literal)
                        }
                    }
                }
                reply.complete = (flags & kDNSServiceFlagsMoreComing) == 0
            }, context)
        receive(lookup, status: status, isDone: { box.complete }, isCancelled: isCancelled, deadline: deadline)
        return box.complete && !isCancelled() ? box.hosts : []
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
            let status = poll(&descriptor, 1, max(1, Int32(min(left, pollSlice) * 1000)))
            if status == 0 || (status < 0 && errno == EINTR) { continue }
            guard status > 0, descriptor.revents & Int16(POLLIN) != 0,
                  descriptor.revents & Int16(POLLERR | POLLHUP | POLLNVAL) == 0,
                  DNSServiceProcessResult(ref) == kDNSServiceErr_NoError else { break }
        }
    }
}

/// One bounded, cancelable resolve operation. Cancel lands at the next
/// short poll slice; delivery rechecks op identity + generation on the
/// session queue before touching the session.
final class LANResolveOp: @unchecked Sendable {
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

/// Admission and delivery ownership are separate. A cancelled worker keeps
/// its slot until it actually returns.
final class LANResolveAdmission {
    private let capacity: Int
    private var waiting: [String] = []
    private var current: [String: LANResolveOp] = [:]
    private var slots: Set<ObjectIdentifier> = []
    private var nextID: Int64 = 0

    init(capacity: Int = 8) { self.capacity = capacity }

    func enqueue(_ key: String) {
        cancel(key)
        waiting.append(key)
    }

    func cancel(_ key: String) {
        waiting.removeAll { $0 == key }
        current.removeValue(forKey: key)?.cancel()
    }

    func retire() {
        waiting.removeAll()
        for op in current.values { op.cancel() }
        current.removeAll()
    }

    func next(generation: Int) -> LANResolveOp? {
        guard slots.count < capacity, !waiting.isEmpty else { return nil }
        let key = waiting.removeFirst()
        nextID += 1
        let op = LANResolveOp(key: key, generation: generation, resolveId: nextID)
        current[key] = op
        slots.insert(ObjectIdentifier(op))
        return op
    }

    func finish(_ op: LANResolveOp) -> Bool {
        guard slots.remove(ObjectIdentifier(op)) != nil, current[op.key] === op else { return false }
        current.removeValue(forKey: op.key)
        return true
    }
}

/// Owns all platform work and route issuance on its private serial queue.
final class LANBrowseSource: @unchecked Sendable {
    private struct SavedRecords: @unchecked Sendable {
        let values: [PairedMac]
    }

    private struct Observation {
        let row: LANBrowseRow
        let found: LANResolvedEndpoint
        var accepted: LANBrowseHit?
        var lease: LANRouteLease?
        var attempts = 0
    }

    private let session = LANBrowseSeam.BrowseSession()
    private let queue = DispatchQueue(label: "dev.appshare.lan-browse")
    private let resolveQueue = DispatchQueue(label: "dev.appshare.lan-resolve", attributes: .concurrent)
    private var browser: NWBrowser?
    private var monitor: NWPathMonitor?
    private var generation = 0
    private var closed = false
    private var rows: [String: Observation] = [:]
    private let admission = LANResolveAdmission()

    deinit { retireBrowser() }

    func start() {
        queue.async { [self] in
            guard !closed else { return }
            retireBrowser()
            generation = session.start()
            let gen = generation
            let descriptor = NWBrowser.Descriptor.bonjour(type: LANBrowseSeam.serviceType, domain: "local.")
            let parameters = NWParameters()
            parameters.includePeerToPeer = false
            let browser = NWBrowser(for: descriptor, using: parameters)
            self.browser = browser
            browser.stateUpdateHandler = { [weak self] state in
                guard let self, gen == generation else { return }
                switch state {
                case .failed, .cancelled:
                    retireBrowser()
                case .waiting:
                    for key in Array(rows.keys) { lose(key) }
                default:
                    break
                }
            }
            browser.browseResultsChangedHandler = { [weak self] results, changes in
                guard let self, gen == generation else { return }
                ingest(results: results, changes: changes)
            }
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { [weak self] _ in
                guard let self, gen == generation else { return }
                let invalid = rows.filter { _, observation in
                    if_nametoindex(observation.row.interface.name) != observation.found.iface.interfaceIndex
                }
                for key in invalid.keys { lose(key) }
                pump()
            }
            self.monitor = monitor
            monitor.start(queue: queue)
            browser.start(queue: queue)
        }
    }

    private func retireBrowser() {
        generation = 0
        browser?.cancel()
        browser = nil
        monitor?.cancel()
        monitor = nil
        admission.retire()
        let retired = rows
        rows.removeAll()
        session.close()
        for observation in retired.values { observation.lease?.revoke() }
    }

    private func key(_ row: LANBrowseRow) -> String { "\(row.serviceName)\u{1F}\(row.interface.name)" }

    private func advertisedRows(_ result: NWBrowser.Result) -> [LANBrowseRow] {
        guard case .service(let name, let type, let domain, let bound) = result.endpoint,
              !name.isEmpty, !LANDiscoverySeam.hasNUL(name), LANBrowseSeam.isOurServiceType(type),
              ["local.", "local"].contains(domain.lowercased()) else { return [] }
        return (bound.map { [$0] } ?? result.interfaces).compactMap { interface in
            guard interface.type == .wifi || interface.type == .wiredEthernet,
                  interface.index > 0, if_nametoindex(interface.name) == interface.index else { return nil }
            return LANBrowseRow(serviceName: name, serviceType: type, domain: domain, interface: interface)
        }
    }

    private func ingest(results: Set<NWBrowser.Result>, changes: Set<NWBrowser.Result.Change>) {
        var observed: [String: LANBrowseRow] = [:]
        var ambiguous = Set<String>()
        for row in results.flatMap(advertisedRows) {
            let key = key(row)
            if let old = observed.updateValue(row, forKey: key),
               old.interface != row.interface || old.serviceType != row.serviceType || old.domain != row.domain {
                ambiguous.insert(key)
            }
        }
        for key in ambiguous { observed.removeValue(forKey: key) }
        for key in Array(rows.keys) where observed[key] == nil { lose(key) }

        let changed = Set(changes.flatMap { change -> [String] in
            guard case .changed(let old, let new, _) = change else { return [] }
            return (advertisedRows(old) + advertisedRows(new)).map(key)
        })

        for (key, row) in observed {
            if let old = rows[key] {
                if !changed.contains(key), old.row.interface == row.interface,
                   old.row.serviceType == row.serviceType, old.row.domain == row.domain { continue }
                lose(key)
            }
            // Admit at the same cap as the seam, so no tracked OS row is
            // independently evicted by a second map.
            guard rows.count < LANBrowseSeam.maxPending else { continue }
            let kind = row.interface.type == .wifi ? "wifi" : "wiredEthernet"
            let found = LANResolvedEndpoint(
                serviceName: row.serviceName, serviceType: row.serviceType, domain: row.domain,
                hostLiteral: "", port: 0,
                iface: LANInterfaceIdentity(name: row.interface.name, kind: kind,
                                            interfaceIndex: UInt32(row.interface.index)))
            guard session.onFound(generation: generation, endpoint: found) else { continue }
            rows[key] = Observation(row: row, found: found)
            admission.enqueue(key)
        }
        pump()
    }

    private func lose(_ key: String) {
        admission.cancel(key)
        guard let observation = rows.removeValue(forKey: key) else { return }
        _ = session.onLost(generation: generation, serviceName: observation.row.serviceName,
                           interfaceName: observation.row.interface.name)
        observation.lease?.revoke()
    }

    private func pump() {
        while let op = admission.next(generation: generation) {
            guard var observation = rows[op.key] else {
                _ = admission.finish(op)
                continue
            }
            observation.attempts += 1
            rows[op.key] = observation
            let found = observation.found
            resolveQueue.async { [self, op, found] in
                let outcome = Self.resolve(found, op: op)
                queue.async { [self] in finish(op, outcome: outcome) }
            }
        }
    }

    private static func resolve(_ found: LANResolvedEndpoint, op: LANResolveOp) -> LANResolvedEndpoint? {
        guard !op.isCancelled, let index = found.iface.interfaceIndex, index > 0,
              if_nametoindex(found.iface.name) == index else { return nil }
        let now = ProcessInfo.processInfo.systemUptime
        guard let target = LANDNSResolve.resolveTarget(
            name: found.serviceName, type: found.serviceType, domain: found.domain, interfaceIndex: index,
            isCancelled: { op.isCancelled },
            deadline: now + LANBrowseSeam.resolveTimeoutSeconds
        ), !op.isCancelled, let entries = LANTxtWire.parse(target.txt) else { return nil }
        let hosts = LANDNSResolve.numericHosts(
            target: target.host, interfaceIndex: index, isCancelled: { op.isCancelled },
            deadline: now + 2 * LANBrowseSeam.resolveTimeoutSeconds)
        var endpoint = found
        endpoint.port = Int(target.port)
        endpoint.txtEntries = entries
        endpoint.resolveId = op.resolveId
        return LANBrowseSeam.normalizeFirst(hosts, base: endpoint)?.0
    }

    private func finish(_ op: LANResolveOp, outcome: LANResolvedEndpoint?) {
        defer { pump() }
        guard admission.finish(op), generation == op.generation, var observation = rows[op.key] else { return }
        if let outcome, let hit = LANBrowseSeam.normalizeEndpoint(outcome),
           if_nametoindex(observation.row.interface.name) == observation.found.iface.interfaceIndex,
           session.onResolved(generation: generation, endpoint: outcome) {
            observation.accepted = hit
            rows[op.key] = observation
        } else if observation.attempts < 2 {
            admission.enqueue(op.key)
        }
    }

    func routeLeases(saved: [PairedMac]) async -> [LANRouteLease] {
        let records = SavedRecords(values: saved)
        return await withCheckedContinuation { continuation in
            queue.async { [self] in
                let saved = records.values
                let leases = session.snapshotPairedCandidates(saved: saved).compactMap { candidate -> LANRouteLease? in
                    let key = candidate.serviceName + "\u{1F}" + candidate.interfaceName
                    guard var observation = rows[key], let hit = observation.accepted,
                          let match = LANDiscoverySeam.matchSaved(tag: hit.tag, in: saved),
                          let index = observation.found.iface.interfaceIndex, index > 0,
                          candidate.interfaceIndex == index, if_nametoindex(candidate.interfaceName) == index,
                          LANBrowseSeam.ownerMatches(candidate: candidate, tag: hit.tag, saved: match,
                                                     interfaceName: hit.interfaceName, interfaceIndex: index) else { return nil }
                    if let lease = observation.lease, lease.isCurrent, lease.saved == match { return lease }
                    observation.lease?.revoke()
                    let lease = LANRouteLease(candidate: candidate, saved: match,
                                              interface: observation.row.interface, generation: generation)
                    observation.lease = lease
                    rows[key] = observation
                    return lease
                }
                continuation.resume(returning: leases)
            }
        }
    }

    func revokeLeases(forMacID macID: String) {
        queue.async { [self] in
            for key in Array(rows.keys) where rows[key]?.lease?.saved.macID == macID {
                let lease = rows[key]?.lease
                rows[key]?.lease = nil
                lease?.revoke()
            }
        }
    }

    func stop() {
        queue.async { [self] in
            closed = true
            retireBrowser()
        }
    }
}
