import Darwin
import dnssd
import Foundation
import Network

// Thin live Bonjour browse/resolve adapter, R2/3: guarded entry objects over
// the tested LANBrowseSeam event layer. No caller in this slice: nothing in
// the pod instantiates these types, starts a browser, or opens a connection
// here. It exists so the wiring round has exact, SDK-checked platform
// boundaries instead of another claims-only seam.
//
// Live mapping (archived from pinned host 612a9efd, Apache-2.0):
// - discovery: NWBrowser for descriptor .bonjour(type: "_appshare._tcp",
//   domain: "local.") like StreamClient's browser; results map per
//   (bound ?? interfaces) exactly like RemoteConnector.BonjourRoute.advertised,
//   keeping only wifi/wiredEthernet interfaces and the local. domain.
// - resolve: interface-bound DNSServiceResolve with
//   kDNSServiceFlagsForceMulticast on if_nametoindex(interface), polled to a
//   per-route deadline, then DNSServiceGetAddrInfo (IPv4+IPv6) with
//   getnameinfo(NI_NUMERICHOST) numerics — the RemoteConnector.resolve /
//   resolveHost path, archived here. Replies must arrive on the advertising
//   interface index or they are dropped; TXT comes from the resolve reply's
//   wire bytes parsed by LANTxtWire (occurrence-counted, case-preserved).
// - address preference and TXT door/tag checks stay in LANBrowseSeam
//   (pickNumericHost order + normalizeFirst eligibility); the adapter feeds
//   raw literals and raw TXT, never decisions.
// - network loss: the owner drives noteNetworkLoss() (from its path
//   monitor), which cancels the browser and retires the session; dial-time
//   on-link egress re-proof stays with the downstream TLS opener
//   (LANBoundRoute in LANAuthenticatedSession.swift).
//
// Observed data, never labels: rows carry the NWEndpoint.service name/type/
// domain verbatim plus the reporting NWInterface (name/index/type). The
// kind string is derived from NWInterface.type by switch (unknown kinds
// reject); scope proof is the interface index match at resolve time. Any row
// that cannot prove scope is dropped (reported unavailable) — no stand-in
// interface is ever chosen.
//
// Ownership: this file only. No instantiation, no calls, no activation on
// this machine. The proof exercises only LANTxtWire (pure) and the session;
// this adapter is covered by the iphonesimulator SDK typecheck.

/// DNSService TXT wire bytes (RFC 6763 §6.1) parsed occurrence-counted.
/// Each entry is <length><characters>; a key with no '=' is a bare value
/// (""); keys keep their case and duplicates keep their order.
enum LANTxtWire {
    /// Parse TXT wire bytes. Empty input is an authoritative empty record.
    /// Nil on truncation (corrupt: the caller treats the row as TXT
    /// unavailable, which fails closed downstream).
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
            // Keys/values are UTF-8 here (r/p/TXT display); undecodable
            // bytes become U+FFFD and fail closed at match time, while an
            // embedded NUL rejects the row outright in the seam.
            let text = String(bytes: raw, encoding: .utf8) ?? ""
            if let equals = text.firstIndex(of: "=") {
                out.append(LANTXTEntry(key: String(text[..<equals]),
                                       value: String(text[text.index(after: equals)...])))
            } else {
                out.append(LANTXTEntry(key: text, value: ""))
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

/// Interface-bound archived resolver (RemoteConnector.resolve/resolveHost).
/// All entry points are synchronous with caller deadlines and perform no
/// dialing: numeric literals only, interface-index checked.
enum LANDNSResolve {
    /// Resolve the service target on the advertising interface: port plus
    /// raw TXT wire bytes. Nil when unresolvable, off-interface, past the
    /// deadline, or otherwise unprovable (the row is then unavailable).
    static func resolveTarget(name: String, type: String, domain: String,
                              interfaceIndex: UInt32,
                              deadline: Double) -> (port: UInt16, txt: Data)? {
        guard interfaceIndex != 0 else { return nil }
        final class Box {
            let expected: UInt32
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
                                       name, type, domain, { _, _, interface, error, _, _, port, txtLen, txtRecord, raw in
            guard let raw else { return }
            let reply = Unmanaged<Box>.fromOpaque(raw).takeUnretainedValue()
            guard error == kDNSServiceErr_NoError, interface == reply.expected,
                  port != 0 else { return }
            reply.port = UInt16(bigEndian: port)
            if let txtRecord, txtLen > 0 {
                reply.txt = Data(bytes: txtRecord, count: Int(txtLen))
            }
            reply.complete = true
        }, context)
        receive(service, status: status, isDone: { box.complete }, deadline: deadline)
        guard box.complete, box.port > 0 else { return nil }
        return (box.port, box.txt)
    }

    /// Numeric host literals for a resolved target, interface-checked.
    /// Mirrors resolveHost: Add-flag records only, getnameinfo NI_NUMERICHOST,
    /// first-usable batch semantics (deduplicated, interface-matching).
    static func numericHosts(target: String, port _: UInt16,
                             interfaceIndex: UInt32,
                             deadline: Double) -> [String] {
        guard interfaceIndex != 0 else { return [] }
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
                        if !reply.hosts.contains(literal) {
                            reply.hosts.append(literal)
                        }
                    }
                }
                reply.complete = (flags & kDNSServiceFlagsMoreComing) == 0
            }, context)
        receive(lookup, status: status, isDone: { box.complete }, deadline: deadline)
        return box.hosts
    }

    private static func receive(_ ref: DNSServiceRef?, status: DNSServiceErrorType,
                                isDone: () -> Bool, deadline: Double) {
        guard status == kDNSServiceErr_NoError, let ref else { return }
        defer { DNSServiceRefDeallocate(ref) }
        while !isDone() {
            let left = deadline - ProcessInfo.processInfo.systemUptime
            guard left > 0 else { break }
            var descriptor = pollfd(fd: DNSServiceRefSockFD(ref),
                                    events: Int16(POLLIN), revents: 0)
            guard poll(&descriptor, 1, Int32(left * 1000)) > 0,
                  DNSServiceProcessResult(ref) == kDNSServiceErr_NoError else { break }
        }
    }
}

/// Live browser source: owns one NWBrowser, feeds a LANBrowseSeam session,
/// resolves per service/interface with incrementing resolve IDs. Construct
/// and start only in the wiring round. All callbacks hop to `queue`, the
/// session's serialization scope.
final class LANBrowseSource {
    private let session: LANBrowseSeam.BrowseSession
    private let queue: DispatchQueue
    private var browser: NWBrowser?
    private var generation: Int = -1
    private var nextResolveId: Int64 = 0
    private var closed = false
    /// Keys announced to the session (service + interface), for set-diff
    /// loss reporting when a row disappears from browse results.
    private var announced = Set<String>()

    init(session: LANBrowseSeam.BrowseSession, queue: DispatchQueue) {
        self.session = session
        self.queue = queue
    }

    /// Start browsing on a fresh session generation. No-op when closed.
    func start() {
        queue.async { [self] in
            guard !closed else { return }
            announced.removeAll()
            generation = session.start()
            let descriptor = NWBrowser.Descriptor.bonjour(
                type: LANBrowseSeam.serviceType, domain: "local.")
            let parameters = NWParameters()
            parameters.includePeerToPeer = false
            let browser = NWBrowser(for: descriptor, using: parameters)
            self.browser = browser
            browser.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .failed, .cancelled:
                    queue.async { [weak self] in self?.noteNetworkLoss() }
                default:
                    break
                }
            }
            browser.browseResultsChangedHandler = { [weak self] results, _ in
                guard let self else { return }
                queue.async { [weak self] in self?.ingest(results: results) }
            }
            browser.start(queue: queue)
        }
    }

    private func ingest(results: Set<NWBrowser.Result>) {
        let gen = generation
        guard gen >= 0 else { return }
        var seen = Set<String>()
        for result in results {
            guard case .service(let name, let type, let domain, let bound) = result.endpoint else { continue }
            let interfaces = bound.map { [$0] } ?? result.interfaces
            for interface in interfaces {
                guard interface.type == .wifi || interface.type == .wiredEthernet else { continue }
                let key = name + "\u{1F}" + interface.name
                seen.insert(key)
                if announced.contains(key) { continue }
                announced.insert(key)
                let row = LANBrowseRow(serviceName: name, serviceType: type,
                                       domain: domain, interface: interface)
                found(row: row, generation: gen)
            }
        }
        // Set-diff loss: rows announced before but absent now are lost per
        // service/interface; survivors on other interfaces are untouched.
        let lostKeys = announced.subtracting(seen)
        for key in lostKeys {
            announced.remove(key)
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
        resolve(row: row, kind: kind, generation: gen)
    }

    private func resolve(row: LANBrowseRow, kind: String, generation gen: Int) {
        nextResolveId += 1
        let resolveId = nextResolveId
        let queue = queue
        queue.async { [self] in
            let index = if_nametoindex(row.interface.name)
            guard index != 0, index == UInt32(row.interface.index) else { return }
            let deadline = ProcessInfo.processInfo.systemUptime + LANBrowseSeam.resolveTimeoutSeconds
            guard let target = LANDNSResolve.resolveTarget(
                name: row.serviceName, type: row.serviceType, domain: row.domain,
                interfaceIndex: index, deadline: deadline) else { return }
            let hosts = LANDNSResolve.numericHosts(
                target: row.serviceName, port: target.port,
                interfaceIndex: index, deadline: deadline)
            // TXT wire bytes from the resolve reply: occurrence-counted.
            // Truncation (nil) leaves raw unavailable, which fails closed.
            let entries = LANTxtWire.parse(target.txt)
            let endpoint = LANResolvedEndpoint(
                serviceName: row.serviceName, serviceType: row.serviceType, domain: row.domain,
                hostLiteral: "", port: Int(target.port),
                iface: LANInterfaceIdentity(name: row.interface.name, kind: kind,
                                            interfaceIndex: index),
                txtEntries: entries, txtMap: [:], resolveId: resolveId)
            guard let (winner, _) = LANBrowseSeam.normalizeFirst(hosts, base: endpoint) else { return }
            var resolved = winner
            resolved.resolveId = resolveId
            _ = session.onResolved(generation: gen, endpoint: resolved)
        }
    }

    /// Report one advertised row lost (per service/interface).
    func noteLost(serviceName: String, interfaceName: String) {
        queue.async { [self] in
            _ = session.onLost(generation: generation,
                               serviceName: serviceName, interfaceName: interfaceName)
        }
    }

    /// Stop the browser and retire the session.
    func stop() {
        queue.async { [self] in
            closed = true
            browser?.cancel()
            browser = nil
            announced.removeAll()
            session.close()
        }
    }

    /// Network loss/change: cancel the browser, retire everything.
    /// The owner calls this from its path monitor; dial-time egress
    /// re-proof stays downstream.
    func noteNetworkLoss() {
        queue.async { [self] in
            closed = true
            browser?.cancel()
            browser = nil
            announced.removeAll()
            session.onNetworkLoss()
        }
    }
}
