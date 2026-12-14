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

protocol LANLease: AnyObject, Sendable {
    var observation: LANEnrollmentLease { get }
    var isCurrent: Bool { get }
    func observeRevocation(_ close: @escaping @Sendable () -> Void) -> (@Sendable () -> Void)?
}

// A resolved service carries no device authority. Only the browser issues it.
final class LANEnrollmentLease: LANLease, Identifiable, @unchecked Sendable {
    let id = UUID()
    let hit: LANBrowseHit
    let interface: NWInterface
    let interfaceIndex: UInt32
    let generation: Int
    let resolveID: Int64
    private let lifetime = LANRouteLifetime()
    var observation: LANEnrollmentLease { self }

    fileprivate init(hit: LANBrowseHit, interface: NWInterface, generation: Int, resolveID: Int64) {
        self.hit = hit
        self.interface = interface
        self.interfaceIndex = UInt32(interface.index)
        self.generation = generation
        self.resolveID = resolveID
    }

    var isCurrent: Bool {
        lifetime.isCurrent && if_nametoindex(interface.name) == interfaceIndex && lifetime.isCurrent
    }

    func observeRevocation(_ close: @escaping @Sendable () -> Void) -> (@Sendable () -> Void)? {
        lifetime.observe(close)
    }

    fileprivate func revoke() { lifetime.revoke() }
}

final class LANRouteLease: LANLease, @unchecked Sendable {
    let observation: LANEnrollmentLease
    let savedOwner: HomeAuthorization
    var saved: HomeRecord { savedOwner.record }

    fileprivate init(observation: LANEnrollmentLease, savedOwner: HomeAuthorization) {
        self.observation = observation
        self.savedOwner = savedOwner
    }

    var isCurrent: Bool { observation.isCurrent && savedOwner.isCurrent }

    func observeRevocation(_ close: @escaping @Sendable () -> Void) -> (@Sendable () -> Void)? {
        guard let unwatchRoute = observation.observeRevocation(close) else { return nil }
        guard let unwatchSaved = savedOwner.observeRevocation(close) else {
            unwatchRoute()
            return nil
        }
        return { unwatchRoute(); unwatchSaved() }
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
        guard receive(service, status: status, isDone: { box.complete }, isCancelled: isCancelled, deadline: deadline),
              let host = box.host, !host.isEmpty, box.port > 0 else { return nil }
        return (host, box.port, box.txt)
    }

    /// Keep one query alive across completed batches until a usable answer
    /// arrives. A later removal must also withdraw an earlier off-link Add.
    static func resolveAddress(target: String, base: LANResolvedEndpoint,
                               isCancelled: () -> Bool, deadline: Double) -> LANResolvedEndpoint? {
        guard let interfaceIndex = base.iface.interfaceIndex, interfaceIndex > 0, !target.isEmpty,
              let door = LANBrowseSeam.door(for: base), door != .plain,
              LANBrowseSeam.tag(for: base) != nil, !isCancelled(),
              ProcessInfo.processInfo.systemUptime < deadline else { return nil }
        final class Box {
            let expected: UInt32
            var hosts: [String] = []
            var failed = false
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
                guard error == kDNSServiceErr_NoError else { reply.failed = true; return }
                guard interface == reply.expected else { return }
                var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                guard let address, getnameinfo(address, socklen_t(address.pointee.sa_len),
                                               &name, socklen_t(name.count), nil, 0,
                                               NI_NUMERICHOST) == 0 else { reply.failed = true; return }
                let literal = String(cString: name)
                if (flags & kDNSServiceFlagsAdd) == 0 {
                    reply.hosts.removeAll { $0 == literal }
                } else if !reply.hosts.contains(literal) {
                    reply.hosts.append(literal)
                }
                reply.complete = (flags & kDNSServiceFlagsMoreComing) == 0
            }, context)
        var winner: LANResolvedEndpoint?
        let done = receive(lookup, status: status, isDone: {
            if box.failed { return true }
            guard box.complete else { return false }
            box.complete = false
            let sources = LANLinkSource.current(name: base.iface.name, index: interfaceIndex)
            winner = LANBrowseSeam.normalizeFirst(box.hosts, base: base) { hit in
                guard let (_, destination) = LANLinkSource.destination(hit.hostHint, index: interfaceIndex)
                else { return false }
                return sources.contains { $0.reaches(destination) }
            }?.0
            return winner != nil
        }, isCancelled: isCancelled, deadline: deadline)
        return done ? winner : nil
    }

    private static func receive(_ ref: DNSServiceRef?, status: DNSServiceErrorType,
                                isDone: () -> Bool, isCancelled: () -> Bool,
                                deadline: Double, pollSlice: Double = 0.1) -> Bool {
        guard status == kDNSServiceErr_NoError, let ref else { return false }
        defer { DNSServiceRefDeallocate(ref) }
        while !isCancelled() {
            let left = deadline - ProcessInfo.processInfo.systemUptime
            guard left > 0 else { break }
            var descriptor = pollfd(fd: DNSServiceRefSockFD(ref),
                                    events: Int16(POLLIN), revents: 0)
            let status = poll(&descriptor, 1, max(1, Int32(min(left, pollSlice) * 1000)))
            if status == 0 || (status < 0 && errno == EINTR) { continue }
            guard status > 0, descriptor.revents & Int16(POLLIN) != 0,
                  descriptor.revents & Int16(POLLERR | POLLHUP | POLLNVAL) == 0,
                  DNSServiceProcessResult(ref) == kDNSServiceErr_NoError,
                  !isCancelled(), ProcessInfo.processInfo.systemUptime < deadline else { break }
            if isDone() { return !isCancelled() && ProcessInfo.processInfo.systemUptime < deadline }
        }
        return false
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
    private struct Observation {
        let row: LANBrowseRow
        let found: LANResolvedEndpoint
        var accepted: LANEnrollmentLease?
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
    // Queue-owned inputs to the exhaustion predicate below.
    private var browserFailed = false
    private var policyDenied = false
    private var pathChecked = false
    private var pathHasWifi = false
    private var pathHasEthernet = false
    private let exhaustedLock = NSLock()
    private var exhausted = false

    /// True once the platform browse can never yield a lease until it is
    /// restarted. Read across queues by HomeMirrorRoute; an empty-but-live
    /// browse stays false so it still waits out its window.
    var isExhausted: Bool { exhaustedLock.withLock { exhausted } }

    private func refreshExhausted() {
        guard LANBrowseSeam.browseExhausted(
            browserFailed: browserFailed, policyDenied: policyDenied,
            pathChecked: pathChecked, hasWifi: pathHasWifi, hasEthernet: pathHasEthernet)
        else { return }
        exhaustedLock.withLock { exhausted = true }
    }

    typealias Enrollment = @Sendable ([LANEnrollmentLease], String?) -> Void
    private let enrollment: Enrollment?

    init(enrollment: Enrollment? = nil) { self.enrollment = enrollment }

    private func publishChoices() {
        guard let enrollment, !closed else { return }
        let choices = rows.values.compactMap(\.accepted).filter {
            $0.interface.type == .wifi && $0.isCurrent && Base64URL.decode($0.hit.tag)?.count == 12
        }.sorted { $0.hit.serviceName < $1.hit.serviceName }
        let labels = choices.map { HomePolicy.clean($0.hit.serviceName).lowercased() }
        if Set(labels).count != labels.count { enrollment([], "ambiguous") }
        else { enrollment(choices, nil) }
    }

    deinit { retireBrowser() }

    func start() {
        queue.async { [self] in
            guard !closed else { return }
            retireBrowser()
            generation = session.start()
            let gen = generation
            let browser = Self.makeBrowser()
            self.browser = browser
            browser.stateUpdateHandler = { [weak self] state in
                guard let self, gen == generation else { return }
                switch state {
                case .failed(let error), .waiting(let error):
                    for key in Array(rows.keys) { lose(key) }
                    if case .dns(let code) = error, code == DNSServiceErrorType(kDNSServiceErr_PolicyDenied) {
                        policyDenied = true
                        enrollment?([], "local-denied")
                    } else if case .failed = state {
                        browserFailed = true
                        enrollment?([], "unavailable")
                    }
                    refreshExhausted()
                case .cancelled:
                    retireBrowser()
                default:
                    break
                }
            }
            browser.browseResultsChangedHandler = { [weak self] results, changes in
                guard let self, gen == generation else { return }
                ingest(results: results, changes: changes)
            }
            let monitor = enrollment == nil ? NWPathMonitor() : NWPathMonitor(requiredInterfaceType: .wifi)
            monitor.pathUpdateHandler = { [weak self] path in
                guard let self, gen == generation else { return }
                // The generic Home monitor also covers wired Ethernet, so the
                // terminal predicate is interface availability: Wi-Fi off
                // with cellular active has no LAN route.
                pathChecked = true
                pathHasWifi = path.availableInterfaces.contains { $0.type == .wifi }
                pathHasEthernet = path.availableInterfaces.contains { $0.type == .wiredEthernet }
                if !pathHasWifi && !pathHasEthernet {
                    for key in Array(rows.keys) { lose(key) }
                }
                refreshExhausted()
                if enrollment != nil && path.status != .satisfied {
                    for key in Array(rows.keys) { lose(key) }
                    enrollment?([], "no-wifi")
                    return
                }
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
        browserFailed = false
        policyDenied = false
        pathChecked = false
        pathHasWifi = false
        pathHasEthernet = false
        exhaustedLock.withLock { exhausted = false }
        browser?.cancel()
        browser = nil
        monitor?.cancel()
        monitor = nil
        admission.retire()
        let retired = rows
        rows.removeAll()
        session.close()
        for observation in retired.values { observation.accepted?.revoke() }
    }

    private func key(_ row: LANBrowseRow) -> String { "\(row.serviceName)\u{1F}\(row.interface.name)" }

    fileprivate static func makeBrowser() -> NWBrowser {
        let descriptor = NWBrowser.Descriptor.bonjour(type: LANBrowseSeam.serviceType, domain: "local.")
        let parameters = NWParameters()
        parameters.includePeerToPeer = false
        return NWBrowser(for: descriptor, using: parameters)
    }

    fileprivate static func advertisedRows(_ result: NWBrowser.Result) -> [LANBrowseRow] {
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
        for row in results.flatMap(Self.advertisedRows) {
            let key = key(row)
            if let old = observed.updateValue(row, forKey: key),
               old.interface != row.interface || old.serviceType != row.serviceType || old.domain != row.domain {
                ambiguous.insert(key)
            }
        }
        if !ambiguous.isEmpty { enrollment?([], "ambiguous") }
        for key in ambiguous { observed.removeValue(forKey: key) }
        for key in Array(rows.keys) where observed[key] == nil { lose(key) }

        let changed = Set(changes.flatMap { change -> [String] in
            switch change {
            case .added(let result), .removed(let result):
                return Self.advertisedRows(result).map(key)
            case .changed(let old, let new, _):
                return (Self.advertisedRows(old) + Self.advertisedRows(new)).map(key)
            default:
                return []
            }
        })

        for (key, row) in observed {
            if enrollment != nil && row.interface.type != .wifi { continue }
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
        observation.accepted?.revoke()
        publishChoices()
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
        var endpoint = found
        endpoint.port = Int(target.port)
        endpoint.txtEntries = entries
        endpoint.resolveId = op.resolveId
        return LANDNSResolve.resolveAddress(target: target.host, base: endpoint, isCancelled: { op.isCancelled },
                                            deadline: now + 2 * LANBrowseSeam.resolveTimeoutSeconds)
    }

    private func finish(_ op: LANResolveOp, outcome: LANResolvedEndpoint?) {
        defer { pump() }
        guard admission.finish(op), generation == op.generation, var observation = rows[op.key] else { return }
        if let outcome, let hit = LANBrowseSeam.normalizeEndpoint(outcome),
           if_nametoindex(observation.row.interface.name) == observation.found.iface.interfaceIndex,
           session.onResolved(generation: generation, endpoint: outcome) {
            observation.accepted = LANEnrollmentLease(hit: hit, interface: observation.row.interface,
                                                       generation: generation, resolveID: op.resolveId)
            rows[op.key] = observation
            publishChoices()
        } else if observation.attempts < 2 {
            admission.enqueue(op.key)
        }
    }

    func routeLeases(for saved: HomeAuthorization) async -> [LANRouteLease] {
        let owners = await HomePairingStore.shared.matchingOwners()
        return await withCheckedContinuation { continuation in
            queue.async { [self] in
                var leases = [LANRouteLease]()
                var targets = Set<String>()
                for key in rows.keys.sorted() {
                    guard var row = rows[key], let resolved = row.accepted, resolved.generation == generation,
                          resolved.isCurrent, saved.isCurrent,
                          saved.record.source != "wifi" || resolved.interface.type == .wifi,
                          LANRecognitionTag.matches(resolved.hit.tag, recognitionKey: saved.record.recognition),
                          owners.contains(where: { $0 === saved }),
                          !owners.contains(where: { $0 !== saved && LANRecognitionTag.matches(
                              resolved.hit.tag, recognitionKey: $0.record.recognition) })
                    else { continue }
                    let hit = resolved.hit
                    let target = "\(hit.hostHint.lowercased())|\(hit.port)|\(resolved.interfaceIndex)"
                    guard targets.insert(target).inserted else { continue }
                    if let lease = row.lease, lease.savedOwner === saved, lease.isCurrent {
                        leases.append(lease)
                    } else {
                        let lease = LANRouteLease(observation: resolved, savedOwner: saved)
                        row.lease = lease
                        rows[key] = row
                        leases.append(lease)
                    }
                }
                continuation.resume(returning: leases)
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

// A display observation owns a separate browser. It never resolves, reads TXT,
// captures saved owners or issues leases. Only the Home dial uses those paths.
final class HomeDiscoveryObservation: @unchecked Sendable {
    struct Snapshot: Equatable {
        enum Phase: String { case searching, ready, policyDenied, unavailable, failed }
        var phase: Phase
        var names: [String] = []
        var unnamedCount = 0

        static func failure(_ error: NWError, waiting: Bool) -> Self {
            if case .dns(let code) = error, code == DNSServiceErrorType(kDNSServiceErr_PolicyDenied) {
                return Self(phase: .policyDenied)
            }
            return Self(phase: waiting ? .unavailable : .failed)
        }

        static func ready(_ instances: some Sequence<String>) -> Self {
            var seen = Set<String>()
            var snapshot = Self(phase: .ready)
            for instance in instances {
                guard seen.insert(instance).inserted else { continue }
                // 319 advertises "AppShare on <localized name>". Only pass exact
                // public model labels, never arbitrary instance or owner text.
                let prefix = "AppShare on "
                let label = instance.hasPrefix(prefix) ? String(instance.dropFirst(prefix.count)) : instance
                switch label {
                case "Mac", "Mac Studio", "Mac mini", "Mac Pro", "MacBook", "MacBook Pro",
                     "MacBook Air", "iMac", "iMac Pro":
                    snapshot.names.append(instance)
                default:
                    snapshot.unnamedCount += 1
                }
                if seen.count == LANBrowseSeam.maxPending { break }
            }
            snapshot.names.sort()
            return snapshot
        }
    }

    private let emit: (Snapshot) -> Void
    private var snapshot = Snapshot(phase: .searching)
    private var browser: NWBrowser?
    private var notifications: [NSObjectProtocol] = []

    init(emit: @escaping (Snapshot) -> Void) { self.emit = emit }

    deinit {
        browser?.cancel()
        for token in notifications { NotificationCenter.default.removeObserver(token) }
    }

    func refresh() {
        guard !notifications.isEmpty else { return }
        emit(snapshot)
    }

    // All callbacks run on main. Unlock can restore the saved list even when
    // Bonjour has already failed, so its observer outlives the browser.
    func start(unlock: Notification.Name, resign: Notification.Name) {
        let center = NotificationCenter.default
        notifications.append(center.addObserver(forName: unlock, object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        })
        notifications.append(center.addObserver(forName: resign, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.browser?.cancel()
            self.browser = nil
            for token in notifications { center.removeObserver(token) }
            notifications.removeAll()
        })
        let browser = LANBrowseSource.makeBrowser()
        self.browser = browser
        browser.stateUpdateHandler = { [weak self] state in
            guard let self, let browser = self.browser else { return }
            switch state {
            case .ready:
                update(browser.browseResults)
            case .waiting(let error):
                publish(.failure(error, waiting: true))
            case .failed(let error):
                self.browser = nil
                browser.cancel()
                publish(.failure(error, waiting: false))
            case .cancelled:
                self.browser = nil
                publish(Snapshot(phase: .unavailable))
            default:
                break
            }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self, self.browser != nil, snapshot.phase == .ready else { return }
            update(results)
        }
        browser.start(queue: .main)
    }

    private func update(_ results: Set<NWBrowser.Result>) {
        publish(.ready(results.lazy.flatMap(LANBrowseSource.advertisedRows).map(\.serviceName)))
    }

    private func publish(_ value: Snapshot) {
        guard snapshot != value else { return }
        snapshot = value
        emit(value)
    }
}
