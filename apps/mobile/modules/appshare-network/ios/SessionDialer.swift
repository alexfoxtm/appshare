import CryptoKit
import Foundation
import Network
import Security

// Pinned session + pairing dial seam: the narrow cross-pod Swift API for the
// mirror transport (A2) and the pairing exchange. No JavaScript reaches this
// file. One dial per call: resolve the peer through the embedded engine,
// present the one-use proof to the local bridge, then run TLS 1.3 pinned to
// the saved fingerprint with this device's certificate-backed identity.
// Session connections send kind 23 (hello) first — enforced: any other first
// frame throws `helloRequired`. Pairing connections speak `appshare-pair/1`
// with kind 19 out and kind 20 back, then close.
//
// Ported from AppShare's Apache-2.0 sources at 612a9efd5acbb0de3a5f366f1fd5fa4bd4728e02:
//   vendor/sill/iOSClient/RemoteConnector.swift (session `.session` pin,
//     pairing `.pairing` pin, stagger/whole-dial deadlines, ALPN rejection)
//   vendor/sill/iOSClient/EmbeddedBridgeFramer.swift (proof preamble)
//   vendor/sill/Sources/StreamProtocol/RemoteTLS.swift (client half:
//     TLS 1.3 only, tickets/resumption off, pin-only verify, TCP options)
//   vendor/sill/iOSClient/StreamClient+Remote.swift (hello kind 23 first)
//   vendor/sill/Sources/StreamProtocol/RemoteIdentity.swift (certificate
//     identity presented to the handshake)
// See this module's README for the notice.
//
// Ownership and cancellation, mirroring the native pattern:
// - Session dials read the identity (`DeviceIdentity.existing()`) and never
//   mint a key; the pairing path creates it (`loadOrCreate()`) only after it
//   holds a live bridge, just before TLS.
// - Every callback captures its attempt id: a new dial cancels older pending
//   attempts first, teardown is exact-once, and a stale callback can never
//   drive a newer session. `close`/`release` are idempotent.
// - One lock-guarded owner per attempt exists before the task handler, so
//   cancellation that lands before the connection exists still settles
//   exactly once and every later step refuses to proceed. A session handed
//   to a cancelled caller is released before the throw.
// - Swift Task cancellation cancels the connection and settles with
//   `DialError.cancelled`.
// - Settlement is lock-guarded, so any caller queue (serial or not) is safe.
//
// Public cross-pod surface (verified from a distinct importing module — see
// the round-3 receipt): `SessionDialer`, `SessionDialerSession`,
// `DialError`. Pairing-channel types stay internal to this pod.
// No Expo import, so the simulator-SDK typecheck covers this file.

// MARK: - Public cross-pod API

/// Swift-only dial errors. The Expo boundary maps these to safe codes.
public enum DialError: Error, Equatable {
    case notPaired
    case bridgeUnavailable
    case identityUnavailable
    case tlsFailed
    case identityMismatch
    case alpnMismatch
    case timeout
    case cancelled
    /// A non-hello frame was sent before the mandatory first kind 23.
    case helloRequired
}

/// One live session: the pinned connection, hello/frame senders, and the
/// exact-once release. Constructed only by `SessionDialer.dial`; the first
/// send must be `sendHello` (kind 23), enforced below. The mirror transport
/// (A2) owns the returned instance and calls `release()` exactly once, which
/// closes the bridge and cancels the connection.
public final class SessionDialerSession {
    /// The pinned connection, for the mirror frame loop. Read-only.
    public var connection: NWConnection { state.connection }
    private let state: SessionDialerSessionState

    internal init(connection: NWConnection, bridge: NetworkEngine.Bridge) {
        self.state = SessionDialerSessionState(connection: connection, bridge: bridge)
    }

    /// Idempotent release. Safe to call twice and from any queue.
    public func release() { state.release() }

    /// Whether `release` already closed the connection and its bridge.
    var isReleased: Bool { state.isReleased }

    /// Sends kind 23 first, before anything else on a session connection.
    public func sendHello(_ hello: SessionHello) async throws {
        try await state.sendHello(Wire.encode(hello))
    }

    /// One framed message out (mirror kinds 8/9/…, keyframe requests, …).
    /// Throws `helloRequired` until `sendHello` has gone out.
    public func sendFrame(kind: UInt8, payload: Data) async throws {
        try await state.sendFrame(kind: kind, payload: payload)
    }
}

enum StreamFrameHeaderLimits {
    static let maxClientPayload = 4 * 1024 * 1024
}

/// Lock-guarded session state: exact-once release plus hello-first
/// enforcement. The mirror transport cannot emit a session frame before the
/// host has judged its hello.
final class SessionDialerSessionState {
    private let lock = NSLock()
    let connection: NWConnection
    private let bridge: NetworkEngine.Bridge
    private var released = false
    private var helloSent = false

    init(connection: NWConnection, bridge: NetworkEngine.Bridge) {
        self.connection = connection
        self.bridge = bridge
    }

    var currentConnection: NWConnection { connection }

    var isReleased: Bool { lock.withLock { released } }

    func release() {
        let first = lock.withLock {
            guard !released else { return false }
            released = true
            return true
        }
        guard first else { return }
        connection.cancel()
        bridge.close()
    }

    func sendHello(_ payload: Data) async throws {
        let bytes = StreamFrame.serialize(kind: PairingWireKind.hello.rawValue, payload: payload)
        try await send(bytes: bytes)
        lock.withLock { helloSent = true }
    }

    func sendFrame(kind: UInt8, payload: Data) async throws {
        let allowed = lock.withLock { helloSent && !released }
        guard allowed else {
            let gone = lock.withLock { released }
            throw gone ? DialError.cancelled : DialError.helloRequired
        }
        guard payload.count <= StreamFrameHeaderLimits.maxClientPayload else {
            throw DialError.tlsFailed
        }
        try await send(bytes: StreamFrame.serialize(kind: kind, payload: payload))
    }

    private func send(bytes: Data) async throws {
        try await withCheckedThrowingContinuation { (next: CheckedContinuation<Void, Error>) in
            connection.send(content: bytes, completion: .contentProcessed { error in
                if let error { next.resume(throwing: error) }
                else { next.resume() }
            })
        }
    }
}

// MARK: - Dial entry points

/// The narrow cross-pod dialer. Session dials read the existing identity and
/// never mint a key; the pairing path creates it only after holding a live
/// bridge, just before TLS.
public enum SessionDialer {
    // MARK: Attempt registry (stale attempts never drive newer sessions)

    private static let registryLock = NSLock()
    private static var sessionAttempt = 0
    private static var pendingSession: [Int: () -> Void] = [:]

    private static func beginSessionAttempt(cancel: @escaping () -> Void) -> Int {
        registryLock.lock(); defer { registryLock.unlock() }
        for (_, c) in pendingSession { c() }
        pendingSession.removeAll()
        sessionAttempt += 1
        pendingSession[sessionAttempt] = cancel
        return sessionAttempt
    }

    private static func endSessionAttempt(_ id: Int) {
        registryLock.lock(); defer { registryLock.unlock() }
        pendingSession.removeValue(forKey: id)
    }

    private static func isSessionCurrent(_ id: Int) -> Bool {
        registryLock.lock(); defer { registryLock.unlock() }
        return pendingSession[id] != nil
    }

    // MARK: Session dial

    /// Dial `mac.peer` pinned to its saved fingerprint. Reads only this
    /// module's `PairedMacs` store (no legacy migration) and the existing
    /// device identity — a dial after a backup restore throws
    /// `identityUnavailable` instead of minting a key the Mac never saw.
    /// Throws a safe error without a live peer; never synthesizes one. The
    /// whole dial (bridge + TLS) is bounded by `timeout`.
    public static func dial(peer: String,
                            in list: [PairedMac],
                            queue: DispatchQueue,
                            timeout: TimeInterval = PairingWire.wholeDial) async throws -> SessionDialerSession {
        guard !peer.isEmpty, let mac = list.first(where: { $0.peer == peer }),
              let pin = Base64URL.decode(mac.fingerprint), pin.count == 32 else {
            throw DialError.notPaired
        }
        guard let identity = DeviceIdentity.existing() else {
            throw DialError.identityUnavailable
        }
        return try await dialBridge(peer: peer, pin: pin, identity: identity,
                                    alpn: PairingWire.sessionALPN, queue: queue, timeout: timeout)
    }

    /// `isCurrent` is the caller's exact-owner fence: it is checked before the
    /// engine dial, before TLS starts and once more before a ready connection is
    /// handed out. A false answer settles `cancelled` and never returns a socket.
    static func dialBridge(peer: String,
                           pin: Data,
                           identity: RemoteIdentity,
                           alpn: String,
                           queue: DispatchQueue,
                           timeout: TimeInterval,
                           isCurrent: @escaping @Sendable () -> Bool = { true }) async throws -> SessionDialerSession {
        // One lock-guarded owner for this attempt's terminal state. It is
        // created before the task handler, so cancellation that lands before
        // the connection exists still settles exactly once and every later
        // step refuses to proceed.
        let pending = PendingDial()
        let attempt = beginSessionAttempt { pending.cancel() }
        defer { endSessionAttempt(attempt) }
        do {
            let session = try await withTaskCancellationHandler(operation: {
                try await withCheckedThrowingContinuation { (next: CheckedContinuation<SessionDialerSession, Error>) in
                    // A task that is already cancelled never installs (it
                    // resumes at once) instead of suspending with no one to
                    // settle it.
                    if pending.cancelled || Task.isCancelled {
                        next.resume(throwing: CancellationError())
                        return
                    }
                    let settler = Settler(next: next, attempt: attempt)
                    guard pending.setSettler(settler) else {
                        settler.settle(.failure(DialError.cancelled))
                        return
                    }
                    NetworkEngine.queue.async {
                        guard !pending.cancelled, isSessionCurrent(attempt), !settler.isSettled else {
                            pending.cancel()
                            return
                        }
                        guard isCurrent() else {
                            settler.settle(.failure(DialError.cancelled))
                            return
                        }
                        guard let bridge = NetworkEngine.dial(peerID: peer) else {
                            settler.settle(.failure(DialError.bridgeUnavailable))
                            return
                        }
                        queue.async {
                            startTLS(bridge: bridge, peer: peer, pin: pin, identity: identity,
                                     alpn: alpn, queue: queue,
                                     attempt: attempt, settler: settler, pending: pending,
                                     isCurrent: isCurrent)
                        }
                    }
                    queue.asyncAfter(deadline: .now() + timeout) {
                        if settler.settleTimeout(DialError.timeout) { pending.cancelConnection() }
                    }
                }
            }, onCancel: {
                pending.cancel()
            })
            // A session handed to a cancelled caller is released, never kept.
            if pending.cancelled || Task.isCancelled {
                session.release()
                throw DialError.cancelled
            }
            return session
        } catch {
            if error is CancellationError { throw DialError.cancelled }
            throw error
        }
    }

    static func startTLS(bridge: NetworkEngine.Bridge,
                         peer: String,
                         pin: Data,
                         identity: RemoteIdentity,
                         alpn: String,
                         queue: DispatchQueue,
                         attempt: Int,
                         settler: Settler<SessionDialerSession>,
                         pending: PendingDial,
                         isCurrent: @escaping @Sendable () -> Bool) {
        guard !pending.cancelled, isSessionCurrent(attempt), !settler.isSettled, isCurrent() else {
            bridge.close()
            _ = pending.cancel()
            return
        }
        let verification = Verification()
        let tls = tlsOptions(identity: identity, pin: pin, verification: verification, alpn: alpn, queue: queue)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        tcp.keepaliveInterval = 2
        tcp.keepaliveCount = 3
        tcp.connectionDropTime = 15
        tcp.connectionTimeout = .init(PairingWire.dialTimeout)
        let parameters = ProofPreamble.parameters(token: bridge.takeToken(), tls: tls, tcp: tcp)
        parameters.serviceClass = .interactiveVideo
        guard let endpointPort = NWEndpoint.Port(rawValue: bridge.port) else {
            bridge.close()
            settler.settle(.failure(DialError.bridgeUnavailable))
            return
        }
        let connection = NWConnection(host: NWEndpoint.Host("127.0.0.1"), port: endpointPort, using: parameters)
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                guard !pending.cancelled, isSessionCurrent(attempt), !settler.isSettled else {
                    connection.cancel()
                    bridge.close()
                    return
                }
                guard isCurrent() else {
                    connection.cancel()
                    bridge.close()
                    settler.settle(.failure(DialError.cancelled))
                    return
                }
                guard verification.matched, verification.presented != nil else {
                    connection.cancel()
                    bridge.close()
                    settler.settle(.failure(verification.presented == nil ? DialError.tlsFailed : DialError.identityMismatch))
                    return
                }
                guard negotiatedALPN(connection) == alpn else {
                    connection.cancel()
                    bridge.close()
                    settler.settle(.failure(DialError.alpnMismatch))
                    return
                }
                let session = SessionDialerSession(connection: connection, bridge: bridge)
                if !settler.settle(.success(session)) { session.release() }
            case .waiting(let error):
                if isTerminal(error) {
                    connection.cancel()
                    bridge.close()
                    settler.settle(.failure(classify(error, verification: verification)))
                }
            case .failed(let error):
                connection.cancel()
                bridge.close()
                settler.settle(.failure(classify(error, verification: verification)))
            case .cancelled:
                bridge.close()
                settler.settle(.failure(DialError.cancelled))
            default:
                break
            }
        }
        guard isCurrent(), pending.start(connection, queue: queue) else {
            connection.stateUpdateHandler = nil
            connection.cancel()
            bridge.close()
            settler.settle(.failure(DialError.cancelled))
            return
        }
    }

    // MARK: - Pairing channel (production `PairingChannel`)

    /// Serial queue for pairing-open deadline timers only. It is never the
    /// engine dial queue: a blocked synchronous dial must not hold its own
    /// deadline hostage.
    private static let openerTimer = DispatchQueue(label: "dev.appshare.pairing-opener-timer")

    /// Opens the pinned `appshare-pair/1` channel for `link`: bridge dial,
    /// then TLS pinned to the link key with this device's identity.
    ///
    /// - `mintIdentity` provides the device identity. The production module
    ///   passes a closure that checks the attempt is still current and mints
    ///   atomically under the single ownership boundary, so a reset, forget
    ///   or replacement that lands first cannot be followed by a late mint.
    ///   The whole-open bound starts before the engine dial, and the engine
    ///   dial itself is raced against task cancellation and that bound on an
    ///   independent timer: a bridge that arrives late (after cancel or
    ///   timeout won) is closed exactly once by the waiter, never used.
    ///   Budgets derive from the monotonic clock across stages.
    static func openPairingChannel(link: EmbeddedPairLink,
                                   timeout: TimeInterval = PairingWire.wholeDial,
                                   mintIdentity: @escaping () throws -> RemoteIdentity) async throws -> NWPairingChannel {
        let startedNanos = PairingClock.now()
        let waiter = BridgeWaiter()
        let winner: BridgeResult = await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { (next: CheckedContinuation<BridgeResult, Never>) in
                waiter.set(next)
                NetworkEngine.queue.async {
                    waiter.settle(.engine(NetworkEngine.dial(peerID: link.node)))
                }
                openerTimer.asyncAfter(deadline: .now() + timeout) {
                    waiter.settle(.timeout)
                }
            }
        }, onCancel: {
            waiter.cancel()
        })
        let bridge: NetworkEngine.Bridge
        switch winner {
        case .engine(let dialed):
            guard let dialed else { throw DialError.bridgeUnavailable }
            bridge = dialed
        case .timeout:
            throw DialError.timeout
        case .cancelled:
            throw DialError.cancelled
        }
        // Pre-TLS-start ownership: a cancelled attempt or an exhausted bound
        // reclaims the bridge before any key is touched.
        if Task.isCancelled { bridge.close(); throw DialError.cancelled }
        let remainingAfterDial = timeout - PairingClock.elapsed(since: startedNanos)
        guard remainingAfterDial > 0 else { bridge.close(); throw DialError.timeout }
        // Atomic with reset/forget/replace (the module holds its boundary
        // across the currency check and the mint): no late mint.
        let identity: RemoteIdentity
        do {
            identity = try mintIdentity()
        } catch let error as DialError where error == .cancelled {
            bridge.close()
            throw DialError.cancelled
        } catch {
            bridge.close()
            throw DialError.identityUnavailable
        }
        let remaining = timeout - PairingClock.elapsed(since: startedNanos)
        guard remaining > 0 else { bridge.close(); throw DialError.timeout }
        return try await NWPairingChannel.open(bridge: bridge, pin: link.fingerprint,
                                               identity: identity, timeout: remaining)
    }

    // MARK: - TLS

    /// TLS 1.3 client options presenting the certificate-backed identity and
    /// pinning the peer's key. The key check is type + size via attributes
    /// first (a non-P-256 key never reaches the point-shape check); trust is
    /// the pin alone — names, dates and chains mean nothing.
    static func tlsOptions(identity: RemoteIdentity,
                           pin: Data?,
                           verification: Verification,
                           alpn: String,
                           requireChallenge: Bool = false,
                           queue: DispatchQueue) -> NWProtocolTLS.Options {
        let options = NWProtocolTLS.Options()
        let sec = options.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(sec, .TLSv13)
        sec_protocol_options_set_max_tls_protocol_version(sec, .TLSv13)
        if requireChallenge {
            sec_protocol_options_set_challenge_block(sec, { _, complete in
                verification.challenged(identity.fingerprint)
                complete(identity.tls)
            }, queue)
        } else {
            sec_protocol_options_set_local_identity(sec, identity.tls)
        }
        sec_protocol_options_set_tls_tickets_enabled(sec, false)
        sec_protocol_options_set_tls_resumption_enabled(sec, false)
        sec_protocol_options_add_tls_application_protocol(sec, alpn)
        sec_protocol_options_set_tls_server_name(sec, PairingWire.serverName)
        let pinCopy = pin
        sec_protocol_options_set_verify_block(sec, { metadata, _, complete in
            guard let leaf = peerLeaf(metadata),
                  let key = SecCertificateCopyKey(leaf),
                  SPKI.isP256(key),
                  let point = SecKeyCopyExternalRepresentation(SecKeyCopyPublicKey(key) ?? key, nil) as Data?,
                  point.count == 65, point.first == 0x04 else {
                verification.record(presented: nil, matched: false)
                complete(false)
                return
            }
            let digest = SPKI.fingerprint(point: point)
            // A typed code dials without a pin: the PAKE binds this key, and
            // the six-digit comparison is what the person trusts. Every other
            // path requires the pin to match exactly.
            let matched = pinCopy.map { constantTimeEqual(digest, $0) } ?? true
            verification.record(presented: digest, matched: matched)
            complete(matched)
        }, queue)
        return options
    }

    static func peerLeaf(_ metadata: sec_protocol_metadata_t) -> SecCertificate? {
        var leaf: SecCertificate?
        _ = sec_protocol_metadata_access_peer_certificate_chain(metadata) { certificate in
            if leaf == nil { leaf = sec_certificate_copy_ref(certificate).takeRetainedValue() }
        }
        return leaf
    }

    /// The ALPN the ready connection negotiated; nil for none (or not TLS).
    /// Readiness alone is not trust: the caller must compare this with the
    /// expected protocol (RemoteConnector rejects absent/wrong ALPN).
    static func negotiatedALPN(_ connection: NWConnection) -> String? {
        guard let metadata = connection.metadata(definition: NWProtocolTLS.definition)
            as? NWProtocolTLS.Metadata else { return nil }
        let sec = metadata.securityProtocolMetadata
        if #available(iOS 18.5, macOS 15.5, *) {
            guard let pointer = sec_protocol_metadata_copy_negotiated_protocol(sec) else { return nil }
            defer { free(UnsafeMutableRawPointer(mutating: pointer)) }
            return String(cString: pointer)
        }
        return sec_protocol_metadata_get_negotiated_protocol(sec).map { String(cString: $0) }
    }

    static func constantTimeEqual(_ left: Data, _ right: Data) -> Bool {
        guard left.count == right.count else { return false }
        var difference: UInt8 = 0
        for (a, b) in zip(left, right) { difference |= a ^ b }
        return difference == 0
    }

    private static func isTerminal(_ error: NWError) -> Bool {
        if case .tls = error { return true }
        return false
    }

    private static func classify(_ error: NWError, verification: Verification) -> DialError {
        if case .tls(let status) = error, status == -9838 { return .tlsFailed }
        return verification.presented == nil ? .tlsFailed : .identityMismatch
    }

    // MARK: - Proof preamble

    /// Writes the 32 proof bytes before handing the socket to TLS, as the
    /// host's bridge consumes them locally before forwarding to the Mac.
    final class ProofPreamble: NWProtocolFramerImplementation {
        static let label = "AppShare network proof"
        private static let definition = NWProtocolFramer.Definition(implementation: ProofPreamble.self)
        private static let tokenKey = "token"
        private static let tlsKey = "tls"

        static func parameters(token: Data, tls: NWProtocolTLS.Options, tcp: NWProtocolTCP.Options) -> NWParameters {
            let options = NWProtocolFramer.Options(definition: definition)
            options[tokenKey] = token
            options[tlsKey] = tls
            let parameters = NWParameters(tls: nil, tcp: tcp)
            parameters.defaultProtocolStack.applicationProtocols = [options]
            return parameters
        }

        required init(framer: NWProtocolFramer.Instance) {}

        func start(framer: NWProtocolFramer.Instance) -> NWProtocolFramer.StartResult {
            framer.async {
                guard let tls = framer.options[Self.tlsKey] as? NWProtocolTLS.Options,
                      let token = framer.options[Self.tokenKey] as? Data, token.count == 32 else {
                    framer.markFailed(error: .posix(.EINVAL))
                    return
                }
                framer.options[Self.tokenKey] = nil
                do {
                    try framer.prependApplicationProtocol(options: tls)
                } catch {
                    framer.markFailed(error: .posix(.EPROTO))
                    return
                }
                let proof = token
                framer.writeOutput(data: proof)
                framer.passThroughInput()
                framer.passThroughOutput()
                framer.markReady()
            }
            return .willMarkReady
        }

        func handleInput(framer: NWProtocolFramer.Instance) -> Int { 0 }
        func handleOutput(framer: NWProtocolFramer.Instance, message: NWProtocolFramer.Message, messageLength: Int, isComplete: Bool) {}
        func wakeup(framer: NWProtocolFramer.Instance) {}
        func stop(framer: NWProtocolFramer.Instance) -> Bool { true }
        func cleanup(framer: NWProtocolFramer.Instance) {}
    }
}

// MARK: - Settlement and connection holders (lock-guarded: any queue is safe)

/// One bridge-dial race outcome: the engine's answer, the whole-open
/// deadline, or task cancellation. Exactly one wins; a late engine bridge
/// is reclaimed by the waiter, never handed out.
enum BridgeResult {
    case engine(NetworkEngine.Bridge?)
    case timeout
    case cancelled
}

/// Once-only settlement for one bridge wait. Cancellation, the deadline and
/// the engine answer race; a late engine bridge is closed here, so it can
/// never leak past the attempt that waited for it.
final class BridgeWaiter: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<BridgeResult, Never>?
    private var outcome: BridgeResult?

    /// Installs the waiter. If the race already settled (cancel won before
    /// the wait began), resumes at once with that outcome instead of
    /// suspending with no one to settle it.
    func set(_ next: CheckedContinuation<BridgeResult, Never>) {
        let done: BridgeResult? = lock.withLock {
            if let outcome { return outcome }
            continuation = next
            return nil
        }
        if let done { next.resume(returning: done) }
    }

    func settle(_ result: BridgeResult) {
        let next: CheckedContinuation<BridgeResult, Never>? = lock.withLock {
            guard outcome == nil else { return nil }
            outcome = result
            let next = continuation
            continuation = nil
            return next
        }
        if let next {
            next.resume(returning: result)
            return
        }
        // A late engine bridge is reclaimed exactly once, here. Only a
        // non-resource outcome (cancel, timeout) can settle before `set`
        // runs: the opener installs the waiter before dispatching the engine
        // job and the timer, so a winning `.engine` always finds its waiter.
        if case .engine(let bridge?) = result { bridge.close() }
    }

    func cancel() { settle(.cancelled) }
}

/// Holds one TLS wait's settler for the cancellation handler: settlement is
/// lock-guarded and once-only, so cancel, timeout and ready cannot resume
/// the same continuation twice. A cancel that lands before the settler is
/// installed is remembered, and the install settles at once instead of
/// suspending with no one to settle it.
final class WaiterBox: @unchecked Sendable {
    private let lock = NSLock()
    private var settler: Settler<Void>?
    private var cancelledEarly = false

    func set(_ next: Settler<Void>) {
        let early: Bool = lock.withLock {
            if cancelledEarly { return true }
            settler = next
            return false
        }
        if early { next.settle(.failure(DialError.cancelled)) }
    }

    func cancel() {
        let pending: Settler<Void>? = lock.withLock {
            cancelledEarly = true
            let pending = settler
            settler = nil
            return pending
        }
        _ = pending?.settle(.failure(DialError.cancelled))
    }
}

/// Lock-guarded once-only settlement for one attempt.
final class Settler<T>: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var settled = false
    private let resume: (Result<T, Error>) -> Void

    var isSettled: Bool {
        lock.withLock { settled }
    }

    init(next: CheckedContinuation<T, Error>, attempt: Int) {
        self.resume = { result in next.resume(with: result) }
        _ = attempt
    }

    /// Settles once; late calls are dropped. Returns false when already settled.
    @discardableResult
    func settle(_ result: Result<T, Error>) -> Bool {
        let first = lock.withLock {
            guard !settled else { return false }
            settled = true
            return true
        }
        guard first else { return false }
        resume(result)
        return true
    }

    /// Timeout settlement. Returns true when this call won the race.
    func settleTimeout(_ error: Error) -> Bool {
        settle(.failure(error))
    }
}

/// One attempt's terminal state, created before the task handler so
/// cancellation that lands before the connection exists still settles exactly
/// once and every later step refuses to proceed. Lock-guarded: any queue is
/// safe. Only real cancellation sets the flag; the whole-dial timeout settles
/// through the settler and cancels the connection without setting it.
final class PendingDial: @unchecked Sendable {
    private let lock = NSLock()
    private var _cancelled = false
    private var _settler: Settler<SessionDialerSession>?
    private var _connection: NWConnection?

    var cancelled: Bool { lock.withLock { _cancelled } }

    func setSettler(_ settler: Settler<SessionDialerSession>) -> Bool {
        lock.withLock {
            guard !_cancelled else { return false }
            _settler = settler
            return true
        }
    }

    func start(_ connection: NWConnection, queue: DispatchQueue) -> Bool {
        // State updates are asynchronous on the same serial queue as this call.
        lock.withLock {
            guard !_cancelled, _settler?.isSettled == false else { return false }
            _connection = connection
            connection.start(queue: queue)
            return true
        }
    }

    /// Real cancellation: flags, settles once with `.cancelled`, and cancels
    /// any installed connection. Returns whether this call settled.
    @discardableResult
    func cancel() -> Bool {
        let (settler, connection): (Settler<SessionDialerSession>?, NWConnection?) = lock.withLock {
            _cancelled = true
            return (_settler, _connection)
        }
        var settled = false
        if let settler { settled = settler.settle(.failure(DialError.cancelled)) }
        connection?.cancel()
        return settled
    }

    /// Cancels the installed connection without flagging or settling (the
    /// whole-dial timeout path, which settles `.timeout` itself).
    func cancelConnection() {
        let connection: NWConnection? = lock.withLock { _connection }
        connection?.cancel()
    }
}

/// The pinned verify outcome, written under TLS-verify lock and read on the
/// connection queue; every access is lock-guarded.
final class Verification: @unchecked Sendable {
    private let lock = NSLock()
    private var _presented: Data?
    private var _matched = false
    private var _client: Data?
    var client: Data? { lock.withLock { _client } }
    func challenged(_ digest: Data) { lock.withLock { _client = digest } }

    var presented: Data? { lock.withLock { _presented } }
    var matched: Bool { lock.withLock { _matched } }

    func record(presented: Data?, matched: Bool) {
        lock.withLock {
            _presented = presented
            _matched = matched
        }
    }
}

// MARK: - Production pairing channel

/// The NW pairing channel: pinned `appshare-pair/1` to the link key, kind 19
/// out and kind 20 back, then close. Conforms to `PairingChannel` for
/// `NetworkPairing.run`. Reads are deadline-raced against the connection
/// and carry a cancellation handler that cancels it: a read that outlives
/// its deadline, or the attempt's cancellation or close, completes the
/// receive, so no continuation leaks and the exchange join always reclaims
/// the held read.
final class NWPairingChannel: PairingChannel, @unchecked Sendable {
    enum ChannelError: Error {
        case timeout
        case malformed
        case transport(Error)
    }

    let tlsPin: Data
    let deviceFingerprint: Data
    private let connection: NWConnection
    private let bridge: NetworkEngine.Bridge
    /// The channel's own serial queue for TLS state servicing and the
    /// ready deadline. It is never the engine dial queue: an engine
    /// operation parking that queue must not hold the TLS wait hostage.
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var closed = false

    private init(connection: NWConnection, bridge: NetworkEngine.Bridge,
                 tlsPin: Data, deviceFingerprint: Data, queue: DispatchQueue) {
        self.connection = connection
        self.bridge = bridge
        self.tlsPin = tlsPin
        self.deviceFingerprint = deviceFingerprint
        self.queue = queue
    }

    /// Opens the channel: TLS `appshare-pair/1` pinned to `pin` with the
    /// certificate-backed identity, proof preamble first. Whole-open bounded
    /// by `timeout` (which started before the engine dial in
    /// `openPairingChannel`). State servicing and the ready deadline run on
    /// a channel-owned queue, independent of the engine queue.
    static func open(bridge: NetworkEngine.Bridge, pin: Data, identity: RemoteIdentity,
                     timeout: TimeInterval) async throws -> NWPairingChannel {
        let verification = Verification()
        let channelQueue = DispatchQueue(label: "dev.appshare.pairing-tls")
        let tls = SessionDialer.tlsOptions(identity: identity, pin: pin,
                                           verification: verification,
                                           alpn: PairingWire.pairingALPN, queue: channelQueue)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        tcp.keepaliveInterval = 2
        tcp.keepaliveCount = 3
        tcp.connectionDropTime = 15
        tcp.connectionTimeout = .init(PairingWire.dialTimeout)
        let parameters = SessionDialer.ProofPreamble.parameters(token: bridge.takeToken(), tls: tls, tcp: tcp)
        parameters.serviceClass = .interactiveVideo
        guard let endpointPort = NWEndpoint.Port(rawValue: bridge.port) else {
            bridge.close()
            throw DialError.bridgeUnavailable
        }
        let connection = NWConnection(host: NWEndpoint.Host("127.0.0.1"), port: endpointPort, using: parameters)
        let channel = NWPairingChannel(connection: connection, bridge: bridge,
                                        tlsPin: pin, deviceFingerprint: identity.fingerprint, queue: channelQueue)
        do {
            try await channel.waitReady(deadline: timeout, verification: verification)
        } catch {
            channel.close()
            throw error
        }
        return channel
    }

    private func waitReady(deadline: TimeInterval, verification: Verification) async throws {
        // Cancellation that lands during the TLS wait settles here and
        // cancels the connection: the wait can never strand the attempt, and
        // a session handed to an already-cancelled caller is still released
        // by the caller (see `dialBridge`).
        let box = WaiterBox()
        do {
            try await withTaskCancellationHandler(operation: {
                try await withCheckedThrowingContinuation { (next: CheckedContinuation<Void, Error>) in
                    if Task.isCancelled {
                        next.resume(throwing: DialError.cancelled)
                        return
                    }
                    let settler = Settler<Void>(next: next, attempt: 0)
                    box.set(settler)
                    connection.stateUpdateHandler = { [weak self] state in
                        guard let self else { return }
                        switch state {
                        case .ready:
                            guard verification.matched, verification.presented != nil else {
                                settler.settle(.failure(verification.presented == nil ? DialError.tlsFailed : DialError.identityMismatch))
                                return
                            }
                            guard SessionDialer.negotiatedALPN(connection) == PairingWire.pairingALPN else {
                                settler.settle(.failure(DialError.alpnMismatch))
                                return
                            }
                            _ = self
                            settler.settle(.success(()))
                        case .waiting(let error):
                            if case .tls = error { settler.settle(.failure(DialError.tlsFailed)) }
                        case .failed(let error):
                            settler.settle(.failure(error))
                        case .cancelled:
                            settler.settle(.failure(DialError.cancelled))
                        default:
                            break
                        }
                    }
                    queue.asyncAfter(deadline: .now() + deadline) { [weak self] in
                        if settler.settleTimeout(DialError.timeout) { self?.connection.cancel() }
                    }
                    connection.start(queue: queue)
                }
            }, onCancel: {
                box.cancel()
                connection.cancel()
            })
        } catch {
            connection.cancel()
            throw error
        }
    }

    func sendPairRequest(_ request: PairRequest) async throws {
        try await send(kind: PairingWireKind.pairRequest.rawValue, payload: Wire.encode(request))
    }

    func sendCompareAnswer(_ answer: PairCompareAnswer) async throws {
        try await send(kind: PairingWireKind.pairRequest.rawValue, payload: Wire.encode(answer))
    }

    private func send(kind: UInt8, payload: Data) async throws {
        let bytes: Data
        do {
            bytes = try WireFrame.encode(kind: kind, payload: payload)
        } catch {
            throw ChannelError.malformed
        }
        try await withCheckedThrowingContinuation { (next: CheckedContinuation<Void, Error>) in
            connection.send(content: bytes, completion: .contentProcessed { error in
                if let error { next.resume(throwing: ChannelError.transport(error)) }
                else { next.resume() }
            })
        }
    }

    func readResult(deadline: TimeInterval) async throws -> PairResult {
        let header = try await receiveExactly(StreamHeader.length, deadline: deadline)
        guard let parsed = StreamFrame.parseHeader(header),
              parsed.kind == PairingWireKind.pairResult.rawValue,
              parsed.payloadLength > 0,
              parsed.payloadLength <= StreamHeader.maxPairingPayload else {
            throw ChannelError.malformed
        }
        let body = try await receiveExactly(parsed.payloadLength, deadline: deadline)
        guard let result = Wire.decode(PairResult.self, from: body) else {
            throw ChannelError.malformed
        }
        return result
    }

    private func receiveExactly(_ count: Int, deadline: TimeInterval) async throws -> Data {
        try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask {
                // Cancellation cancels the connection, which completes the
                // receive: a held read can never outlive the deadline or a
                // local decline, so the group join always reclaims it.
                try await withTaskCancellationHandler(operation: {
                    try await withCheckedThrowingContinuation { (next: CheckedContinuation<Data, Error>) in
                        self.connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                            if let error { next.resume(throwing: ChannelError.transport(error)) }
                            else if let data, data.count == count { next.resume(returning: data) }
                            else { next.resume(throwing: ChannelError.malformed) }
                        }
                    }
                }, onCancel: {
                    self.connection.cancel()
                })
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(deadline * 1_000_000_000))
                self.connection.cancel()
                throw NetworkPairing.PairingTimeoutError()
            }
            guard let first = try await group.next() else { throw NetworkPairing.PairingTimeoutError() }
            group.cancelAll()
            return first
        }
    }

    func close() {
        let first = lock.withLock {
            guard !closed else { return false }
            closed = true
            return true
        }
        guard first else { return }
        connection.cancel()
        bridge.close()
    }

    deinit { close() }
}
