import CryptoKit
import Foundation
import Network
import Security

// Pinned session dial seam for the mirror module (A2 consumes this; no
// JavaScript reaches it). One dial per call: resolve the peer through the
// embedded engine, present the one-use proof to the local bridge, then run
// TLS 1.3 `appshare/1` pinned to the saved fingerprint with this device's
// identity. The caller owns the returned connection and calls `release`
// exactly once; `release` closes the bridge and cancels the connection.
//
// Ported from AppShare's Apache-2.0 sources at 612a9efd...:
//   vendor/sill/iOSClient/RemoteConnector.swift (session dial, `.session` pin)
//   vendor/sill/iOSClient/EmbeddedBridgeFramer.swift (proof preamble)
//   vendor/sill/Sources/StreamProtocol/RemoteTLS.swift (client half)
//   vendor/sill/iOSClient/StreamClient+Remote.swift (hello kind 23 first)
// See this module's README for the notice.
//
// Every callback captures the dial's `generation`: teardown bumps it first,
// then cancels, closes the engine handle and wipes the proof, so a stale
// callback can never drive a newer session. `close` is idempotent.

enum SessionDialer {
    enum DialError: Error {
        case notPaired
        case bridgeUnavailable
        case identityUnavailable
        case tlsFailed
        case identityMismatch
        case timeout
    }

    /// One live session: the pinned connection and its exact-once release.
    struct Session {
        let connection: NWConnection
        let release: () -> Void
    }

    /// Dial `mac.peer` pinned to its saved fingerprint. Reads only this
    /// module's `PairedMacs` store (no legacy migration) and this device's
    /// identity. Throws a safe error without a live peer; never synthesizes
    /// a connection.
    static func dial(peer: String,
                    in list: [PairedMac],
                    queue: DispatchQueue,
                    timeout: TimeInterval = 20) async throws -> Session {
        guard let mac = list.first(where: { $0.peer == peer }),
              let pin = PairedMacs.decodeBase64URL(mac.fingerprint), pin.count == 32 else {
            throw DialError.notPaired
        }
        guard let identity = DeviceIdentity.existing() ?? (try? DeviceIdentity.loadOrCreate()) else {
            throw DialError.identityUnavailable
        }
        return try await dialBridge(peer: peer, pin: pin, identity: identity, queue: queue, timeout: timeout)
    }

    // MARK: - Transport (client half)

    private static func dialBridge(peer: String,
                                   pin: Data,
                                   identity: SecKey,
                                   queue: DispatchQueue,
                                   timeout: TimeInterval) async throws -> Session {
        var bridgeBox: NetworkEngine.Bridge?
        let bridge = await withCheckedContinuation { (next: CheckedContinuation<NetworkEngine.Bridge?, Never>) in
            NetworkEngine.queue.async {
                next.resume(returning: NetworkEngine.dial(peerID: peer))
            }
        }
        guard let live = bridge else { throw DialError.bridgeUnavailable }
        bridgeBox = live
        defer { if bridgeBox != nil { live.close() } }

        let verification = Verification()
        let tls = tlsOptions(identity: identity, pin: pin, verification: verification, queue: queue)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        tcp.keepaliveInterval = 2
        tcp.keepaliveCount = 3
        let parameters = ProofPreamble.parameters(token: live.token, tls: tls, tcp: tcp)
        parameters.serviceClass = .interactiveVideo
        guard let endpointPort = NWEndpoint.Port(rawValue: live.port) else { throw DialError.bridgeUnavailable }
        let connection = NWConnection(host: NWEndpoint.Host("127.0.0.1"), port: endpointPort, using: parameters)

        let generationBox = Generation()
        let generation = generationBox.next()
        try await withCheckedThrowingContinuation { (next: CheckedContinuation<Void, Error>) in
            var settled = false
            let settle: (Result<Void, Error>) -> Void = { result in
                queue.async {
                    guard !settled, generationBox.current == generation else { return }
                    settled = true
                    next.resume(with: result)
                }
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if verification.presented == nil {
                        connection.cancel()
                        settle(.failure(DialError.tlsFailed))
                    } else if !verification.matched {
                        connection.cancel()
                        settle(.failure(DialError.identityMismatch))
                    } else {
                        settle(.success(()))
                    }
                case .waiting(let error):
                    if isTerminal(error) {
                        connection.cancel()
                        settle(.failure(classify(error, verification: verification)))
                    }
                case .failed(let error):
                    connection.cancel()
                    settle(.failure(classify(error, verification: verification)))
                case .cancelled:
                    settle(.failure(DialError.tlsFailed))
                default:
                    break
                }
            }
            queue.asyncAfter(deadline: .now() + timeout) {
                queue.async {
                    guard !settled, generationBox.current == generation else { return }
                    settled = true
                    connection.cancel()
                    next.resume(throwing: DialError.timeout)
                }
            }
            connection.start(queue: queue)
        }

        bridgeBox = nil
        let held = live
        var released = false
        let releaseLock = NSLock()
        return Session(connection: connection) {
            releaseLock.lock()
            let first = !released
            released = true
            releaseLock.unlock()
            guard first else { return }
            generationBox.bump()
            connection.cancel()
            held.close()
        }
    }

    // MARK: - Pin verify

    private final class Verification {
        private let lock = NSLock()
        private(set) var presented: Data?
        private(set) var matched = false
        func record(presented: Data?, matched: Bool) {
            lock.lock(); defer { lock.unlock() }
            self.presented = presented
            self.matched = matched
        }
    }

    private final class Generation {
        private let lock = NSLock()
        private(set) var current = 0
        func next() -> Int {
            lock.lock(); defer { lock.unlock() }
            current += 1
            return current
        }
        func bump() {
            lock.lock(); defer { lock.unlock() }
            current += 1
        }
    }

    private static func tlsOptions(identity: SecKey,
                                   pin: Data,
                                   verification: Verification,
                                   queue: DispatchQueue) -> NWProtocolTLS.Options {
        let options = NWProtocolTLS.Options()
        let sec = options.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(sec, .TLSv13)
        sec_protocol_options_set_max_tls_protocol_version(sec, .TLSv13)
        if let secIdentity = sec_identity_create(identity) {
            sec_protocol_options_set_local_identity(sec, secIdentity)
        }
        sec_protocol_options_set_tls_tickets_enabled(sec, false)
        sec_protocol_options_set_tls_resumption_enabled(sec, false)
        // Session only: `appshare/1`. Pairing uses `appshare-pair/1` in the
        // pairing channel and never lands here.
        sec_protocol_options_add_tls_application_protocol(sec, "appshare/1")
        sec_protocol_options_set_tls_server_name(sec, "appshare")
        let pinCopy = pin
        sec_protocol_options_set_verify_block(sec, { metadata, _, complete in
            guard let leaf = peerLeaf(metadata),
                  let key = SecCertificateCopyKey(leaf),
                  let point = SecKeyCopyExternalRepresentation(key, nil) as Data?,
                  point.count == 65, point.first == 0x04 else {
                verification.record(presented: nil, matched: false)
                complete(false)
                return
            }
            // The pin is SHA-256 of the P-256 SubjectPublicKeyInfo, not of the
            // raw point (RemoteTLS/SPKI).
            var spki = Data([
                0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01,
                0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00,
            ])
            spki.append(point)
            let digest = Data(CryptoKit.SHA256.hash(data: spki))
            let matched = constantTimeEqual(digest, pinCopy)
            verification.record(presented: digest, matched: matched)
            complete(matched)
        }, queue)
        return options
    }

    private static func peerLeaf(_ metadata: sec_protocol_metadata_t) -> SecCertificate? {
        var leaf: SecCertificate?
        _ = sec_protocol_metadata_access_peer_certificate_chain(metadata) { certificate in
            if leaf == nil { leaf = sec_certificate_copy_ref(certificate).takeRetainedValue() }
        }
        return leaf
    }

    private static func constantTimeEqual(_ left: Data, _ right: Data) -> Bool {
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
    private final class ProofPreamble: NWProtocolFramerImplementation {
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
                guard let token = framer.options[Self.tokenKey] as? Data, token.count == 32,
                      let tls = framer.options[Self.tlsKey] as? NWProtocolTLS.Options else {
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
                var proof = token
                framer.writeOutput(data: proof)
                proof.resetBytes(in: 0..<proof.count)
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
