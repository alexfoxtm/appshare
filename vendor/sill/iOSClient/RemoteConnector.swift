import Foundation
import dnssd
import Network
import StreamProtocol

/// One dial of a Mac through the remote door (docs/remote-access-plan.md §7.5): its addresses in
/// RemoteDialPolicy's order, TLS 1.3 from RemoteTLS with this device's certificate, and the first
/// attempt to reach `.ready` as the winner. The others are cancelled at once, so the Mac never
/// serves a second catalog.
///
/// - A session dial (`.session`): attempts start `stagger` apart, or at once when the one before
///   fails; each connect gives up after RemoteTLS.dialTimeout; the whole dial after `wholeDial`.
///   Pinned to the saved Mac's key.
/// - A pairing dial (`.pairing`): one address at a time (pairing is single-use: two attempts
///   reaching the Mac would spend two of its tries), each with the connect timeout. The QR path is
///   pinned to the link's key, so a relay is refused before a byte is sent; the typed path takes
///   any P-256 key and binds the one it saw into its proof.
///
/// `.waiting(e)` ends an attempt at once (Network.framework would wait for a better path; a dial
/// with other addresses to try should not). Every callback arrives on `queue`, the client's
/// network queue, which the winner keeps.
final class RemoteConnector {
    typealias Authorization = (() -> Void) -> Bool

    struct BonjourRoute {
        let name: String
        let type: String
        let domain: String
        let interface: NWInterface
        let direct: Bool

        var key: String { "\(name)|\(type)|\(domain)|\(interface.name)" }

        static func advertised(_ endpoint: NWEndpoint, interfaces: [NWInterface], direct: Bool) -> [Self] {
            guard case .service(let name, let type, let domain, let bound) = endpoint else { return [] }
            return (bound.map { [$0] } ?? interfaces).compactMap { interface in
                Self(endpoint: .service(name: name, type: type, domain: domain, interface: interface),
                     interface: interface, direct: direct)
            }
        }

        init?(endpoint: NWEndpoint, interface preferred: NWInterface?, direct: Bool) {
            guard case .service(let name, let type, let domain, let bound) = endpoint,
                  domain.lowercased() == "local." || domain.lowercased() == "local",
                  let interface = bound ?? preferred,
                  interface.type == .wifi || interface.type == .wiredEthernet else { return nil }
            self.name = name
            self.type = type
            self.domain = domain
            self.interface = interface
            self.direct = direct
        }
    }

    static func matchesCheckedPath(_ connection: NWConnection, endpoint: NWEndpoint) -> Bool {
        guard let path = connection.currentPath, path.status == .satisfied,
              !path.usesInterfaceType(.other), !path.usesInterfaceType(.cellular),
              case .hostPort(let host, let port) = endpoint,
              case .hostPort(let actual, let actualPort)? = path.remoteEndpoint else { return false }
        return port == actualPort && host == actual
    }

    private final class Resolution {
        let index: UInt32
        init(index: UInt32) { self.index = index }
        var host: String?
        var port: UInt16 = 0
        var batch = RemoteDialPolicy.LinkAddressBatch()
        var complete = false
    }

    /// Both lookups use the interface that advertised the row. Only checked numeric addresses leave here.
    static func resolve(_ route: BonjourRoute, deadline: Double) -> [RemoteDialPolicy.Candidate] {
        let index = if_nametoindex(route.interface.name)
        guard index != 0 else { return [] }
        let result = Resolution(index: index)
        let context = Unmanaged.passUnretained(result).toOpaque()
        let flags = DNSServiceFlags(kDNSServiceFlagsForceMulticast | (route.direct ? kDNSServiceFlagsIncludeP2P : 0))
        var service: DNSServiceRef?
        let status = DNSServiceResolve(&service, flags, index, route.name, route.type, route.domain, {
            _, _, interface, error, _, host, port, _, _, raw in
            guard let raw else { return }
            let reply = Unmanaged<Resolution>.fromOpaque(raw).takeUnretainedValue()
            guard error == kDNSServiceErr_NoError, interface == reply.index, let host, port != 0 else { return }
            let target = String(cString: host)
            guard RemoteDialPolicy.isLocalName(target, allowLoopback: false) else { return }
            reply.host = target
            reply.port = UInt16(bigEndian: port)
            reply.complete = true
        }, context)
        receive(service, status: status, result: result, deadline: deadline)
        guard let host = result.host, result.port > 0,
              RemoteDialPolicy.isLocalName(host, allowLoopback: false) else { return [] }
        return RemoteDialPolicy.checkedLinkLiterals(resolveHost(host, port: Int(result.port), index: index, flags: flags, deadline: deadline),
                                                  port: Int(result.port), allowLoopback: false)
    }

    private static func receive(_ ref: DNSServiceRef?, status: DNSServiceErrorType, result: Resolution, deadline: Double) {
        guard status == kDNSServiceErr_NoError, let ref else { return }
        defer { DNSServiceRefDeallocate(ref) }
        while !result.complete {
            let left = deadline - ProcessInfo.processInfo.systemUptime
            guard left > 0 else { break }
            var descriptor = pollfd(fd: DNSServiceRefSockFD(ref), events: Int16(POLLIN), revents: 0)
            guard poll(&descriptor, 1, Int32(left * 1000)) > 0,
                  DNSServiceProcessResult(ref) == kDNSServiceErr_NoError else { break }
        }
    }

    private static func resolveHost(_ host: String, port: Int, index: UInt32, flags: DNSServiceFlags, deadline: Double) -> [String] {
        let result = Resolution(index: index)
        result.port = UInt16(port)
        let context = Unmanaged.passUnretained(result).toOpaque()
        var lookup: DNSServiceRef?
        let status = DNSServiceGetAddrInfo(&lookup, flags, index,
            DNSServiceProtocol(kDNSServiceProtocol_IPv4 | kDNSServiceProtocol_IPv6), host, {
            _, flags, interface, error, _, address, _, raw in
            guard let raw else { return }
            let reply = Unmanaged<Resolution>.fromOpaque(raw).takeUnretainedValue()
            guard interface == reply.index else { return }
            var literal: String?
            if error == kDNSServiceErr_NoError, let address,
               (flags & DNSServiceFlags(kDNSServiceFlagsAdd)) != 0 {
                var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(address, socklen_t(address.pointee.sa_len), &name, socklen_t(name.count),
                               nil, 0, NI_NUMERICHOST) == 0 {
                    literal = String(cString: name)
                }
            }
            reply.complete = reply.batch.answer(literal, port: Int(reply.port),
                                                moreComing: (flags & DNSServiceFlags(kDNSServiceFlagsMoreComing)) != 0)
        }, context)
        receive(lookup, status: status, result: result, deadline: deadline)
        return result.batch.hosts
    }

    private struct Destination {
        let candidate: RemoteDialPolicy.Candidate
        var interface: NWInterface? = nil
        var bonjour: BonjourRoute? = nil
    }

    enum Mode {
        case session(pin: Data)
        case pairing(pin: Data?)
    }

    struct Winner {
        let connection: NWConnection
        let candidate: RemoteDialPolicy.Candidate
        /// The Mac's key as this connection saw it (the pin, or on the typed path whatever it was).
        let fingerprint: Data
        /// The path went through a tunnel interface (a VPN).
        let usedTunnel: Bool
        let bridge: EmbeddedNetwork.Bridge?
        let bonjour: BonjourRoute?
    }

    /// Every attempt failed (or the dial ran out of time): the most telling failure, with the
    /// address it came from.
    struct Failed {
        let failure: RemoteDialPolicy.Failure
        let candidate: RemoteDialPolicy.Candidate?
    }

    private final class Attempt {
        let candidate: RemoteDialPolicy.Candidate
        let connection: NWConnection
        var bridge: EmbeddedNetwork.Bridge?
        let bonjour: BonjourRoute?
        var ended = false
        init(_ candidate: RemoteDialPolicy.Candidate, _ connection: NWConnection, bridge: EmbeddedNetwork.Bridge?, bonjour: BonjourRoute?) {
            self.bonjour = bonjour
            self.candidate = candidate; self.connection = connection
            self.bridge = bridge
        }
    }

    private let queue: DispatchQueue
    private let candidates: [RemoteDialPolicy.Candidate]
    private var destinations: [Destination] = []
    private let mode: Mode
    private let identity: RemoteIdentity
    private let bonjour: [BonjourRoute]
    private let interfaces: [NWInterface]
    private let cancelLock = NSLock()
    private var cancelled = false
    private let authorize: Authorization?
    private let strictLAN: Bool
    let embeddedPeer: EmbeddedNetwork.Peer?
    /// A session dial's other keys by candidate (`Candidate.key`): saved Macs whose key may answer
    /// at that address in the pin's place (RemoteDialPolicy.successors). The winner's `fingerprint`
    /// says which key it met.
    private let successors: [String: [Data]]
    // On `queue`.
    private var attempts: [Attempt] = []
    private var next = 0
    private var results: [(RemoteDialPolicy.Failure, RemoteDialPolicy.Candidate)] = []
    private var finished = false
    private var staggerItem: DispatchWorkItem?
    private var wholeItem: DispatchWorkItem?
    private weak var embeddedPairingConnection: NWConnection?
    private weak var embeddedPairingBridge: EmbeddedNetwork.Bridge?

    /// On `queue`. The winner's state handler is the caller's to replace.
    var onWinner: ((Winner) -> Void)?
    /// On `queue`, once, when no attempt won.
    var onFailed: ((Failed) -> Void)?

    init(candidates: [RemoteDialPolicy.Candidate], mode: Mode, identity: RemoteIdentity, queue: DispatchQueue,
         successors: [String: [Data]] = [:], embeddedPeer: EmbeddedNetwork.Peer? = nil,
         bonjour: [BonjourRoute] = [], authorize: Authorization? = nil, strictLAN: Bool = false, interfaces: [NWInterface] = []) {
        self.interfaces = interfaces
        self.strictLAN = strictLAN
        self.bonjour = bonjour
        self.authorize = authorize
        self.candidates = candidates
        self.successors = successors
        self.mode = mode
        self.identity = identity
        self.queue = queue
        self.embeddedPeer = embeddedPeer
    }

    private var sequential: Bool { if case .pairing = mode { return true }; return false }

    func start() {
        queue.async { [self] in
            guard !finished, canStart() else { finish(); return }
            if candidates.isEmpty, embeddedPeer == nil, bonjour.isEmpty { finish(); return }
            if !sequential || embeddedPeer != nil || candidates.contains(where: { $0.isName }) {
                let item = DispatchWorkItem { [weak self] in self?.outOfTime() }
                wholeItem = item
                queue.asyncAfter(deadline: .now() + RemoteDialPolicy.wholeDial, execute: item)
            }
            if let peer = embeddedPeer {
                EmbeddedNetwork.dial(peerID: peer.id, replyOn: queue, canStart: { [weak self] in self?.canStart() == true }) { [weak self] bridge in
                    guard let self, !self.finished else { return }
                    guard let bridge else { self.finish(); return }
                    // The candidate is for failure messages only. The actual TLS endpoint is the
                    // numeric loopback address and port of this one owned bridge.
                    let candidate = RemoteDialPolicy.Candidate(host: peer.label, port: 47952, kind: MacAddress.vpn, via: "Tailscale")
                    self.startAttempt(candidate, host: .ipv4(.loopback), port: bridge.port, bridge: bridge)
                }
            } else {
                let input = candidates
                let routes = bonjour
                let interfaces = interfaces.filter { $0.type == .wifi || $0.type == .wiredEthernet }
                let strict = strictLAN
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    let endpoints = strict
                        ? Self.resolveLinkDestinations(routes, candidates: input, interfaces: interfaces)
                        : input.flatMap(Self.literalLANEndpoints).map { Destination(candidate: $0) }
                    self?.queue.async { [weak self] in
                        guard let self, !self.finished else { return }
                        self.destinations = endpoints
                        self.startNext()
                    }
                }
            }
        }
    }

    private func canStart() -> Bool {
        cancelLock.withLock { !cancelled && (authorize?({}) ?? true) }
    }

    private static func resolveLinkDestinations(_ routes: [BonjourRoute],
                                                 candidates: [RemoteDialPolicy.Candidate],
                                                 interfaces: [NWInterface]) -> [Destination] {
        var jobs: [(Double) -> [Destination]] = routes.map { route in
            { deadline in resolve(route, deadline: deadline).map { Destination(candidate: $0, interface: route.interface, bonjour: route) } }
        }
        for candidate in candidates {
            if candidate.isName, RemoteDialPolicy.isLocalName(candidate.host, allowLoopback: false) {
                for interface in interfaces {
                    jobs.append { deadline in
                        let index = if_nametoindex(interface.name)
                        guard index != 0, (1...65535).contains(candidate.port) else { return [] }
                        return resolveHost(candidate.host, port: candidate.port, index: index,
                                           flags: DNSServiceFlags(kDNSServiceFlagsForceMulticast), deadline: deadline).map { host in
                            var literal = candidate
                            literal.host = host
                            return Destination(candidate: literal, interface: interface)
                        }
                    }
                }
            } else {
                jobs.append { _ in literalLANEndpoints(candidate).map { Destination(candidate: $0) } }
            }
        }
        var seen = Set<String>()
        return RemoteDialPolicy.resolveLinkRoutes(jobs: jobs).filter {
            seen.insert($0.candidate.key + "|" + ($0.interface?.name ?? "")).inserted
        }
    }

    /// Stops every attempt; nothing is called back afterwards. Any thread.
    func cancel() {
        cancelLock.withLock { cancelled = true }
        queue.async { [self] in
            embeddedPairingConnection?.cancel()
            embeddedPairingBridge?.close()
            guard !finished else { return }
            finished = true
            staggerItem?.cancel(); wholeItem?.cancel()
            for a in attempts where !a.ended {
                a.ended = true; a.connection.cancel(); a.bridge = nil
            }
        }
    }

    // MARK: On `queue`

    private func startNext() {
        guard !finished else { return }
        staggerItem?.cancel(); staggerItem = nil
        guard next < destinations.count else {
            if attempts.allSatisfy(\.ended) { finish() }
            return
        }
        let destination = destinations[next]
        let candidate = destination.candidate
        next += 1
        guard let port = UInt16(exactly: candidate.port), port > 0 else {
            results.append((.noAnswer, candidate))
            startNext()
            return
        }
        let host = NWEndpoint.Host(candidate.host)
        if case .name = host {
            results.append((.noAnswer, candidate))
            startNext()
            return
        }
        startAttempt(candidate, host: host, port: port, bridge: nil, destination: destination)
    }

    /// Resolve Bonjour-style names once, reject foreign destinations, and dial the exact literal
    /// we checked. The system never resolves an arbitrary DNS alias for a legacy connection.
    private static func literalLANEndpoints(_ candidate: RemoteDialPolicy.Candidate) -> [RemoteDialPolicy.Candidate] {
        let allowLoopback = StreamClient.keepsLoopback
        guard candidate.kind != MacAddress.vpn else { return [] }
        if RemoteDialPolicy.isLocalLiteral(candidate.host, allowLoopback: allowLoopback) { return [candidate] }
        guard RemoteDialPolicy.isLocalName(candidate.host, allowLoopback: allowLoopback) else { return [] }
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(candidate.host, nil, &hints, &result) == 0, let result else { return [] }
        defer { freeaddrinfo(result) }
        var seen: Set<String> = []
        return sequence(first: result, next: { $0.pointee.ai_next }).compactMap { entry in
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let address = entry.pointee
            let capacity = socklen_t(host.count)
            guard getnameinfo(address.ai_addr, address.ai_addrlen, &host, capacity, nil, 0, NI_NUMERICHOST) == 0 else { return nil }
            let literal = String(cString: host)
            guard RemoteDialPolicy.isLocalLiteral(literal, allowLoopback: allowLoopback), seen.insert(literal).inserted else { return nil }
            var endpoint = candidate
            endpoint.host = literal
            return endpoint
        }
    }

    private func startAttempt(_ candidate: RemoteDialPolicy.Candidate, host: NWEndpoint.Host, port: UInt16,
                              bridge: EmbeddedNetwork.Bridge?, destination: Destination? = nil) {
        guard let port = NWEndpoint.Port(rawValue: port) else { finish(); return }
        let alpn = sequential ? RemoteTLS.pairingALPN : RemoteTLS.sessionALPN
        let pin: Data? = { switch mode { case .session(let p): return p; case .pairing(let p): return p } }()
        // The whole of trust: the pin, or on the typed pairing path any P-256 key (nil is no P-256).
        // The one TLS builder every connection to a Mac goes through (DeviceTLS).
        let embedded = bridge != nil
        let others: [Data] = {
            if !embedded, !candidate.typed, !candidate.remembered, case .session = mode {
                return successors[candidate.key] ?? []
            }
            return []
        }()
        let refused = WeakConnection()
        let tls = DeviceTLS.options(identity: identity, alpn: alpn, pin: pin, queue: queue, alsoAccept: others) { [weak self] in
            guard let self, !self.finished, embedded,
                  let attempt = self.attempts.first(where: { $0.connection === refused.connection }), !attempt.ended else { return }
            self.end(attempt, .tls(-9808))
        }
        let route = destination?.bonjour
        let parameters = bridge.map {
            EmbeddedBridgeFramer.parameters(token: $0.token, tls: tls, tcp: RemoteTLS.tcpOptions(dialing: true))
        } ?? RemoteTLS.parameters(tls: tls, tcp: RemoteTLS.tcpOptions(dialing: true), peerToPeer: route?.direct == true)
        if bridge == nil {
            parameters.prohibitedInterfaceTypes = [.cellular, .other]
        }
        if bridge == nil { parameters.requiredInterface = destination?.interface }
        let open = { [self] in
            let connection = NWConnection(host: host, port: port, using: parameters)
            refused.connection = connection
            let attempt = Attempt(candidate, connection, bridge: bridge, bonjour: route)
            self.attempts.append(attempt)
            connection.stateUpdateHandler = { [weak self, weak attempt] state in
                guard let self, let attempt else { return }
                self.stateChanged(attempt, state)
            }
            connection.start(queue: self.queue)
        }
        if strictLAN {
            guard bridge == nil, candidate.connectionLink,
                  RemoteDialPolicy.validLinkLiteral(candidate.host, port: candidate.port,
                                                   allowLoopback: StreamClient.keepsLoopback) else { startNext(); return }
        }
        guard cancelLock.withLock({
            guard !cancelled else { return false }
            if let authorize { return authorize(open) }
            open()
            return true
        }) else { bridge?.close(); outOfTime(); return }
        if !sequential && bridge == nil {
            let item = DispatchWorkItem { [weak self] in self?.startNext() }
            staggerItem = item
            queue.asyncAfter(deadline: .now() + RemoteDialPolicy.stagger, execute: item)
        }
    }

    private func stateChanged(_ attempt: Attempt, _ state: NWConnection.State) {
        guard !attempt.ended else { return }
        switch state {
        case .ready:
            guard canStart() else { end(attempt, nil); return }
            if strictLAN {
                guard Self.matchesCheckedPath(attempt.connection, endpoint: attempt.connection.endpoint),
                      case .session(let pin) = mode, RemoteTLS.peerFingerprint(attempt.connection) == pin else {
                    end(attempt, .notSill); return
                }
            }
            guard !finished else { attempt.ended = true; attempt.connection.cancel(); return }
            finished = true
            attempt.ended = true
            staggerItem?.cancel(); wholeItem?.cancel()
            for other in attempts where other !== attempt && !other.ended {
                other.ended = true
                other.connection.cancel()
            }
            let c = attempt.connection
            c.stateUpdateHandler = nil
            let bridge = attempt.bridge
            attempt.bridge = nil
            if bridge != nil, RemoteTLS.negotiatedALPN(c) != (sequential ? RemoteTLS.pairingALPN : RemoteTLS.sessionALPN) {
                c.cancel()
                onFailed?(Failed(failure: .notSill, candidate: attempt.candidate))
                return
            }
            let fp: Data? = RemoteTLS.peerFingerprint(c) ?? {
                if bridge == nil, !attempt.candidate.connectionLink, case .session(let p) = mode { return p }
                return nil
            }()
            guard let fp else { c.cancel(); onFailed?(Failed(failure: .notSill, candidate: attempt.candidate)); return }
            if bridge != nil, sequential {
                embeddedPairingConnection = c
                embeddedPairingBridge = bridge
            }
            onWinner?(Winner(connection: c, candidate: attempt.candidate, fingerprint: fp,
                             usedTunnel: c.currentPath?.usesInterfaceType(.other) ?? false, bridge: bridge,
                             bonjour: attempt.bonjour))
        case .waiting(let error), .failed(let error):
            end(attempt, Self.end(of: error))
        case .cancelled:
            end(attempt, nil)
        default:
            break
        }
    }

    /// An attempt is over: its failure counts (unless it does not, a stranger at a LAN address),
    /// and the next address starts at once.
    private func end(_ attempt: Attempt, _ how: RemoteDialPolicy.End?) {
        attempt.ended = true
        let usedTunnel = attempt.bridge == nil ? attempt.connection.currentPath.map { $0.usesInterfaceType(.other) } : nil
        attempt.bridge = nil
        attempt.connection.cancel()
        if let how, let failure = RemoteDialPolicy.classify(how, candidate: attempt.candidate, usedTunnel: usedTunnel) {
            results.append((failure, attempt.candidate))
        }
        guard !finished else { return }
        if embeddedPeer == nil { startNext() } else { finish() }
    }

    private func outOfTime() {
        guard !finished else { return }
        for a in attempts where !a.ended {
            a.ended = true
            a.connection.cancel()
            let usedTunnel = a.bridge == nil ? a.connection.currentPath.map { $0.usesInterfaceType(.other) } : nil
            a.bridge = nil
            results.append((RemoteDialPolicy.classify(.timeout, candidate: a.candidate, usedTunnel: usedTunnel) ?? .noAnswer, a.candidate))
        }
        finish()
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        staggerItem?.cancel(); wholeItem?.cancel()
        let outcome = RemoteDialPolicy.failed(results, candidates: candidates)
        onFailed?(Failed(failure: outcome.failure, candidate: outcome.candidate))
    }

    /// Network.framework's error as the policy reads it.
    static func end(of error: NWError) -> RemoteDialPolicy.End {
        switch error {
        case .posix(let code): return code == .ETIMEDOUT ? .timeout : .posix(code.rawValue)
        case .dns(let code): return .dns(code)
        case .tls(let status): return .tls(status)
        default: return .notSill
        }
    }
}
