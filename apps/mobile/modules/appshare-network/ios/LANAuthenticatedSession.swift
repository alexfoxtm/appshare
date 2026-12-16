import Darwin
import Foundation
import Network

/// Native ownership of a ready, pinned appshare/1 connection. The frame
/// adapter keeps this owner and calls close when its authorization ends.
public final class LANAuthenticatedSession: @unchecked Sendable {
    private let connection: NWConnection
    private let authorizedPath: @Sendable (NWPath?) -> Bool
    /// Observed route facts for the Settings path projection. Display only:
    /// numeric LAN literals, never a token, name or port.
    let interfaceKind: String
    let localAddress: String?
    let peerAddress: String?
    private let lock = NSLock()
    private var ready = false
    fileprivate(set) var pairingTLS: LANPairing.TLS?
    private var closed = false
    private var unobserve: (@Sendable () -> Void)?

    fileprivate init(
        connection: NWConnection,
        interfaceKind: String = "unknown",
        localAddress: String? = nil,
        peerAddress: String? = nil,
        authorizedPath: @escaping @Sendable (NWPath?) -> Bool
    ) {
        self.connection = connection
        self.interfaceKind = interfaceKind
        self.localAddress = localAddress
        self.peerAddress = peerAddress
        self.authorizedPath = authorizedPath
    }

    /// Check again immediately before handing the connection to the frame adapter.
    public func connectionIfCurrent() -> NWConnection? {
        guard isReady else { return nil }
        guard authorizedPath(connection.currentPath) else { close(); return nil }
        return isReady ? connection : nil
    }

    public func close() {
        let cleanup = lock.withLock { () -> (@Sendable () -> Void)? in
            guard !closed else { return nil }
            closed = true
            connection.forceCancel()
            let cleanup = unobserve
            unobserve = nil
            return cleanup
        }
        cleanup?()
    }

    fileprivate func watch(_ lease: any LANLease) -> Bool {
        guard let cleanup = lease.observeRevocation({ [weak self] in self?.close() }) else { return false }
        let attached = lock.withLock {
            guard !closed else { return false }
            unobserve = cleanup
            return true
        }
        if !attached { cleanup() }
        return attached
    }

    deinit { close() }

    fileprivate var isReady: Bool { lock.withLock { ready && !closed } }

    fileprivate func start(on queue: DispatchQueue) {
        lock.withLock { if !closed { connection.start(queue: queue) } }
    }

    fileprivate func markReady(_ evidence: LANPairing.TLS?) {
        lock.withLock { pairingTLS = evidence; ready = true }
    }

    fileprivate func pathChanged(_ path: NWPath) {
        if isReady && !authorizedPath(path) { close() }
    }
}

enum LANSessionOpenError: Error {
    case stale, noPath, identityUnavailable, timeout, pinMismatch, alpnMismatch, transport
}

enum LANSessionOpener {
    private static let queue = DispatchQueue(label: "dev.appshare.lan-session", attributes: .concurrent)

    /// The browser attests the route and carries the saved-store lifetime.
    /// Run the caller authorization and read-only identity loader off the deadline queue.
    static func open(
        lease: LANRouteLease,
        isCurrent: @escaping @Sendable () -> Bool,
        identityIfPresent: @escaping @Sendable () -> RemoteIdentity?
    ) async throws -> LANAuthenticatedSession {
        guard lease.savedOwner.isCurrent,
              LANRecognitionTag.matches(lease.observation.hit.tag, recognitionKey: lease.saved.recognition),
              lease.saved.source != "wifi" || lease.observation.interface.type == .wifi else {
            throw LANSessionOpenError.stale
        }
        return try await bound(lease: lease, pin: lease.saved.pin, alpn: PairingWire.sessionALPN,
                               deadline: .now() + .seconds(PairingWire.dialTimeout),
                               isCurrent: isCurrent, identityIfPresent: identityIfPresent)
    }

    static func pair(lease: LANEnrollmentLease, pin: Data, digest: Data, until: UInt64,
                     isCurrent: @escaping @Sendable () -> Bool) async throws -> LANAuthenticatedSession {
        guard lease.interface.type == .wifi, pin.count == 32 else { throw LANSessionOpenError.stale }
        return try await bound(lease: lease, pin: pin, alpn: PairingWire.pairingALPN,
                               deadline: DispatchTime(uptimeNanoseconds: until), isCurrent: isCurrent) {
            guard let identity = DeviceIdentity.existing(), identity.fingerprint == digest else { return nil }
            return identity
        }
    }

    private static func bound(lease: any LANLease, pin: Data, alpn: String, deadline: DispatchTime,
                              isCurrent: @escaping @Sendable () -> Bool,
                              identityIfPresent: @escaping @Sendable () -> RemoteIdentity?) async throws -> LANAuthenticatedSession {
        let ownerIsCurrent: @Sendable () -> Bool = {
            lease.isCurrent && isCurrent() && lease.isCurrent
        }
        let pending = LANPendingOpen(deadline: deadline)
        guard lease.isCurrent, let unobserve = lease.observeRevocation({ [weak pending] in
            pending?.fail(LANSessionOpenError.stale)
        }) else { throw LANSessionOpenError.stale }
        defer { unobserve() }
        let session = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { next in
                pending.install(next)
                DispatchQueue.global().asyncAfter(deadline: deadline) { [weak pending] in
                    pending?.fail(LANSessionOpenError.timeout)
                }
                queue.async {
                    guard pending.isOpen else { return }
                    guard ownerIsCurrent() else {
                        pending.fail(LANSessionOpenError.stale)
                        return
                    }
                    guard let route = LANBoundRoute(lease.observation) else {
                        pending.fail(LANSessionOpenError.noPath)
                        return
                    }
                    guard let identity = identityIfPresent() else {
                        pending.fail(LANSessionOpenError.identityUnavailable)
                        return
                    }
                    guard pending.isOpen, ownerIsCurrent(), route.isCurrent else {
                        pending.fail(LANSessionOpenError.stale)
                        return
                    }
                    start(route: route, lease: lease, pin: pin, alpn: alpn, identity: identity, ownerIsCurrent: ownerIsCurrent, pending: pending)
                }
            }
        } onCancel: {
            pending.fail(CancellationError())
        }
        guard !Task.isCancelled else { session.close(); throw CancellationError() }
        guard DispatchTime.now() < deadline else { session.close(); throw LANSessionOpenError.timeout }
        guard lease.isCurrent, session.isReady else { session.close(); throw LANSessionOpenError.stale }
        return session
    }

    private static func start(route: LANBoundRoute, lease: any LANLease, pin: Data, alpn: String, identity: RemoteIdentity,
                              ownerIsCurrent: @escaping @Sendable () -> Bool, pending: LANPendingOpen) {
        let eventQueue = DispatchQueue(label: "dev.appshare.lan-session.events")
        let verification = Verification()
        let tls = SessionDialer.tlsOptions(identity: identity, pin: pin, verification: verification,
                                           alpn: alpn, requireChallenge: alpn == PairingWire.pairingALPN, queue: eventQueue)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        // A silent peer must not keep this link "connected" forever: the
        // bounded keepalive errors the socket, and MirrorLiveTransport
        // already reports a read failure as a lost transport.
        LANKeepalive.configure(tcp)
        let parameters = NWParameters(tls: tls, tcp: tcp)
        guard let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options else {
            pending.fail(LANSessionOpenError.noPath)
            return
        }
        // The bound connection may reach a same-link address only, even if
        // a more-specific gateway route races the interface-prefix check.
        ip.hopLimit = 1
        parameters.requiredInterface = route.interface
        parameters.prohibitedInterfaceTypes = [.other, .cellular, .loopback]
        parameters.includePeerToPeer = false
        parameters.preferNoProxies = true
        parameters.serviceClass = .interactiveVideo

        let connection = NWConnection(to: route.endpoint, using: parameters)
        let session = LANAuthenticatedSession(
            connection: connection,
            interfaceKind: route.interfaceKind,
            localAddress: route.localAddress,
            peerAddress: route.peerAddress
        ) { path in
            ownerIsCurrent() && route.matches(path)
        }
        connection.pathUpdateHandler = { [weak session] path in session?.pathChanged(path) }
        connection.stateUpdateHandler = { [weak pending, weak session, weak connection] state in
            guard let session, let connection else { return }
            switch state {
            case .ready:
                guard let pending else { return }
                guard verification.matched, let digest = verification.presented else { pending.fail(LANSessionOpenError.pinMismatch); return }
                guard SessionDialer.negotiatedALPN(connection) == alpn else {
                    pending.fail(LANSessionOpenError.alpnMismatch)
                    return
                }
                var evidence: LANPairing.TLS?
                if alpn == PairingWire.pairingALPN {
                    guard let client = verification.client, client == identity.fingerprint,
                          let metadata = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata,
                          sec_protocol_metadata_get_negotiated_tls_protocol_version(metadata.securityProtocolMetadata) == .TLSv13,
                          let negotiated = SessionDialer.negotiatedALPN(connection), route.interface.type == .wifi
                    else { pending.fail(LANSessionOpenError.identityUnavailable); return }
                    evidence = .init(negotiatedALPN: negotiated, localSPKIHash: client, leafSPKIHash: digest)
                }
                session.markReady(evidence)
                guard session.connectionIfCurrent() != nil else {
                    pending.fail(LANSessionOpenError.stale)
                    return
                }
                pending.succeed(session)
            case .waiting, .failed:
                let error: LANSessionOpenError
                if !lease.isCurrent {
                    error = .stale
                } else {
                    error = verification.presented != nil && !verification.matched ? .pinMismatch : .transport
                }
                pending?.fail(error)
                session.close()
            case .cancelled:
                if lease.isCurrent {
                    pending?.fail(CancellationError())
                } else {
                    pending?.fail(LANSessionOpenError.stale)
                }
                session.close()
            default:
                break
            }
        }
        guard pending.attach(session) else { session.close(); return }
        guard session.watch(lease), pending.isOpen, ownerIsCurrent(), route.isCurrent else {
            pending.fail(LANSessionOpenError.stale)
            return
        }
        session.start(on: eventQueue)
    }
}

/// Owns a connection while the deadline, cancellation and readiness race.
private final class LANPendingOpen: @unchecked Sendable {
    private let lock = NSLock()
    private let deadline: DispatchTime
    private var next: CheckedContinuation<LANAuthenticatedSession, Error>?
    private var result: Result<LANAuthenticatedSession, Error>?
    private var settling = false
    private var session: LANAuthenticatedSession?

    init(deadline: DispatchTime) { self.deadline = deadline }

    var isOpen: Bool { lock.withLock { !settling } }

    func install(_ continuation: CheckedContinuation<LANAuthenticatedSession, Error>) {
        let finished = lock.withLock {
            if result == nil { next = continuation }
            return result
        }
        if let finished { continuation.resume(with: finished) }
    }

    func attach(_ value: LANAuthenticatedSession) -> Bool {
        lock.withLock {
            guard !settling else { return false }
            session = value
            return true
        }
    }

    func succeed(_ value: LANAuthenticatedSession) {
        finish(.success(value))
    }

    func fail(_ error: Error) {
        finish(.failure(error))
    }

    private func finish(_ outcome: Result<LANAuthenticatedSession, Error>) {
        let settlement: (Result<LANAuthenticatedSession, Error>, LANAuthenticatedSession?)? = lock.withLock {
            guard !settling else { return nil }
            settling = true
            let settled = DispatchTime.now() < deadline ? outcome : .failure(LANSessionOpenError.timeout)
            let held = session
            session = nil
            return (settled, held)
        }
        guard let (settled, held) = settlement else { return }
        if case .failure = settled { held?.close() }
        let wait = lock.withLock {
            result = settled
            let wait = next
            next = nil
            return wait
        }
        wait?.resume(with: settled)
    }
}

struct LANBoundRoute {
    let interface: NWInterface
    let endpoint: NWEndpoint
    private let destination: Data
    private let sources: Set<LANLinkSource>

    init?(_ lease: LANEnrollmentLease) {
        let candidate = lease.hit
        let interface = lease.interface
        guard interface.type == .wifi || interface.type == .wiredEthernet,
              interface.index == lease.interfaceIndex, lease.isCurrent,
              candidate.interfaceName == interface.name, candidate.door != .plain,
              !candidate.hostHint.utf8.contains(0),
              let port = UInt16(exactly: candidate.port), port > 0,
              let endpointPort = NWEndpoint.Port(rawValue: port),
              let literal = LANDiscoverySeam.normalizedLinkLiteral(
                  candidate.hostHint, interfaceName: interface.name, allowLoopback: false
              ) else { return nil }
        guard let (host, destination) = LANLinkSource.destination(literal, index: lease.interfaceIndex) else { return nil }
        let sources = LANLinkSource.current(name: interface.name, index: lease.interfaceIndex)
            .filter { $0.reaches(destination) }
        guard !sources.isEmpty else { return nil }
        self.interface = interface
        self.endpoint = .hostPort(host: host, port: endpointPort)
        self.destination = destination
        self.sources = sources
    }

    private var currentSources: Set<LANLinkSource> {
        LANLinkSource.current(name: interface.name, index: UInt32(interface.index))
    }

    var isCurrent: Bool {
        !sources.isDisjoint(with: currentSources)
    }

    /// "wifi", "ethernet" or "unknown" for the observed bound interface.
    var interfaceKind: String {
        switch interface.type {
        case .wifi: return "wifi"
        case .wiredEthernet: return "ethernet"
        default: return "unknown"
        }
    }

    /// First source address on the bound interface, as a numeric literal.
    var localAddress: String? {
        sources.compactMap { HomePathAddress.format($0.address) }.sorted().first
    }

    /// The Mac's numeric LAN address.
    var peerAddress: String? { HomePathAddress.format(destination) }

    func matches(_ path: NWPath?) -> Bool {
        guard let path, path.status == .satisfied,
              path.usesInterfaceType(interface.type), !path.usesInterfaceType(.other),
              !path.usesInterfaceType(.cellular), !path.usesInterfaceType(.loopback),
              path.availableInterfaces.contains(where: { $0.index == interface.index && $0.name == interface.name }),
              case .hostPort(_, let expectedPort) = endpoint,
              case .hostPort(let peer, let port)? = path.remoteEndpoint,
              port == expectedPort, LANLinkSource.address(peer) == destination,
              peer.interface.map({ $0.index == interface.index }) ?? true,
              case .hostPort(let local, _)? = path.localEndpoint,
              let source = LANLinkSource.address(local), local.interface.map({ $0.index == interface.index }) ?? true
        else { return false }
        return sources.intersection(currentSources)
            .contains { $0.address == source }
    }
}

/// A browse snapshot is only a filter. The dial independently captures and
/// retains the exact source/mask pairs that reached its chosen destination.
struct LANLinkSource: Hashable {
    let address: Data
    let mask: Data

    func reaches(_ destination: Data) -> Bool {
        address.count == destination.count && mask.count == destination.count &&
            address != destination && mask.contains(where: { $0 != 0 }) &&
            zip(zip(address, destination), mask).allSatisfy { ($0.0 & $1) == ($0.1 & $1) }
    }

    static func destination(_ literal: String, index: UInt32) -> (NWEndpoint.Host, Data)? {
        let host = NWEndpoint.Host(literal)
        guard let bytes = address(host),
              !literal.contains("%") || host.interface?.index == Int(index) else { return nil }
        return (host, bytes)
    }

    fileprivate static func address(_ host: NWEndpoint.Host) -> Data? {
        switch host {
        case .ipv4(let value): return value.rawValue
        case .ipv6(let value): return value.rawValue
        default: return nil
        }
    }

    private static func bytes(_ address: UnsafePointer<sockaddr>, family: sa_family_t? = nil) -> Data? {
        switch Int32(family ?? address.pointee.sa_family) {
        case AF_INET:
            guard address.pointee.sa_len >= 8 else { return nil }
            var ip = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            return withUnsafeBytes(of: &ip) { Data($0) }
        case AF_INET6:
            guard address.pointee.sa_len >= 24 else { return nil }
            var ip = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
            let scoped = family == nil && LANDiscoverySeam.isLinkLocalIPv6(ip)
            return withUnsafeBytes(of: &ip) { buffer in
                var data = Data(buffer)
                if scoped {
                    data[2] = 0
                    data[3] = 0
                }
                return data
            }
        default:
            return nil
        }
    }

    static func current(name: String, index: UInt32) -> Set<LANLinkSource> {
        guard index > 0, if_nametoindex(name) == index else { return [] }
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let list else { return [] }
        defer { freeifaddrs(list) }
        let required = UInt32(IFF_UP | IFF_RUNNING)
        let excluded = UInt32(IFF_LOOPBACK | IFF_POINTOPOINT)
        var sources = Set<LANLinkSource>()
        for entry in sequence(first: list, next: { $0.pointee.ifa_next }) {
            let current = entry.pointee
            guard current.ifa_flags & required == required, current.ifa_flags & excluded == 0,
                  String(cString: current.ifa_name) == name,
                  let address = current.ifa_addr, let mask = current.ifa_netmask,
                  let source = bytes(address), let netmask = bytes(mask, family: address.pointee.sa_family)
            else { continue }
            sources.insert(LANLinkSource(address: source, mask: netmask))
        }
        return sources
    }
}

#if DEBUG
extension LANSessionOpener {
    /// r13 fake-Mac lane only (Debug builds; absent from Release). Opens the
    /// pinned `appshare/1` session to the loopback test door: TLS 1.3 pinned to
    /// the saved record's key, this device's identity, no interface binding.
    /// The path predicate stays exact: the ready connection must still be a
    /// loopback path while the caller's owner is current.
    static func openDebugLoopback(port: UInt16, pin: Data, identity: RemoteIdentity,
                                  isCurrent: @escaping @Sendable () -> Bool) async throws -> LANAuthenticatedSession {
        guard pin.count == 32, let endpointPort = NWEndpoint.Port(rawValue: port) else {
            throw LANSessionOpenError.noPath
        }
        let deadline = DispatchTime.now() + .seconds(PairingWire.dialTimeout)
        let pending = LANPendingOpen(deadline: deadline)
        let queue = DispatchQueue(label: "dev.appshare.debug-loopback-session")
        let verification = Verification()
        let tls = SessionDialer.tlsOptions(identity: identity, pin: pin, verification: verification,
                                            alpn: PairingWire.sessionALPN, requireChallenge: true, queue: queue)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        LANKeepalive.configure(tcp)
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.includePeerToPeer = false
        parameters.preferNoProxies = true
        parameters.serviceClass = .interactiveVideo
        let connection = NWConnection(host: .ipv4(.loopback), port: endpointPort, using: parameters)
        let session = LANAuthenticatedSession(
            connection: connection, interfaceKind: "wifi",
            localAddress: "127.0.0.1", peerAddress: "127.0.0.1"
        ) { path in
            isCurrent() && path?.status == .satisfied && path?.usesInterfaceType(.loopback) == true
        }
        return try await withCheckedThrowingContinuation { next in
            pending.install(next)
            DispatchQueue.global().asyncAfter(deadline: deadline) { [weak pending] in
                pending?.fail(LANSessionOpenError.timeout)
            }
            connection.stateUpdateHandler = { [weak pending] state in
                switch state {
                case .ready:
                    guard verification.matched, verification.presented != nil else {
                        pending?.fail(LANSessionOpenError.pinMismatch)
                        connection.cancel()
                        return
                    }
                    guard SessionDialer.negotiatedALPN(connection) == PairingWire.sessionALPN else {
                        pending?.fail(LANSessionOpenError.alpnMismatch)
                        connection.cancel()
                        return
                    }
                    guard isCurrent() else {
                        pending?.fail(CancellationError())
                        connection.cancel()
                        return
                    }
                    session.markReady(nil)
                    guard pending?.attach(session) == true else {
                        session.close()
                        return
                    }
                    pending?.succeed(session)
                case .waiting, .failed:
                    pending?.fail(LANSessionOpenError.transport)
                    session.close()
                case .cancelled:
                    pending?.fail(CancellationError())
                    session.close()
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }
}
#endif
