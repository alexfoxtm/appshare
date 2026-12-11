import CryptoKit
import Foundation
import Network
import Security

// Ported from AppShare's Apache-2.0 sources:
//   Sill iOSClient/EmbeddedBridgeFramer.swift
//   Sill Sources/StreamProtocol/RemoteTLS.swift
// See this module's README for the notice. Only the client half is kept: TLS
// 1.3, the proof framer and the pinned-key verify block.

enum LinkError: Error {
    case invalidRequest
    case notPaired
    case identityMismatch
    case identityUnverified
    case bridgeRefused
    case alpnRefused
    case tlsFailed
    case timeout
    case closed
    case tooLarge
    case storage
}

enum LinkConstantTime {
    static func equal(_ left: String, _ right: String) -> Bool {
        let a = Array(left.utf8)
        let b = Array(right.utf8)
        guard a.count == b.count else { return false }
        var difference: UInt8 = 0
        for index in a.indices { difference |= a[index] ^ b[index] }
        return difference == 0
    }
}

enum LinkFingerprint {
    // The DER prefix of a P-256 SubjectPublicKeyInfo around the uncompressed point.
    private static let p256Header: [UInt8] = [
        0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01,
        0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00,
    ]

    static func of(_ certificate: SecCertificate) -> String? {
        guard let key = SecCertificateCopyKey(certificate),
              let point = SecKeyCopyExternalRepresentation(key, nil) as Data?,
              point.count == 65
        else { return nil }
        var spki = Data(p256Header)
        spki.append(point)
        let digest = SHA256.hash(data: spki)
        return Data(digest).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// The verify block's explicit outcome, kept where the open can read it after
/// the handshake fails. A TLS abort before verification is not an identity failure.
final class LinkVerification {
    enum Outcome {
        case notRun
        case noCertificate
        case mismatch(String)
        case match(String)
    }

    private let lock = NSLock()
    private var value: Outcome = .notRun

    func recordNoCertificate() {
        lock.lock()
        value = .noCertificate
        lock.unlock()
    }

    func record(presented: String, matched: Bool) {
        lock.lock()
        value = matched ? .match(presented) : .mismatch(presented)
        lock.unlock()
    }

    var outcome: Outcome {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    var presented: String? {
        switch outcome {
        case .match(let presented), .mismatch(let presented): return presented
        default: return nil
        }
    }

    var matched: Bool {
        if case .match = outcome { return true }
        return false
    }
}

enum LinkTLS {
    static let serverName = "appshare"
    static let alpn = "appshare-rpc/1"

    static func options(
        identity: SecIdentity,
        expectedFingerprint: String,
        verification: LinkVerification,
        queue: DispatchQueue
    ) -> NWProtocolTLS.Options {
        let options = NWProtocolTLS.Options()
        let sec = options.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(sec, .TLSv13)
        sec_protocol_options_set_max_tls_protocol_version(sec, .TLSv13)
        sec_protocol_options_set_local_identity(sec, sec_identity_create(identity)!)
        sec_protocol_options_set_tls_tickets_enabled(sec, false)
        sec_protocol_options_set_tls_resumption_enabled(sec, false)
        sec_protocol_options_add_tls_application_protocol(sec, alpn)
        sec_protocol_options_set_tls_server_name(sec, serverName)
        sec_protocol_options_set_verify_block(sec, { metadata, _, complete in
            // Trust is the pin: read the leaf as sent, never evaluate its chain.
            guard let leaf = peerLeaf(metadata),
                  let fingerprint = LinkFingerprint.of(leaf)
            else {
                verification.recordNoCertificate()
                complete(false)
                return
            }
            let matched = LinkConstantTime.equal(fingerprint, expectedFingerprint)
            verification.record(presented: fingerprint, matched: matched)
            complete(matched)
        }, queue)
        return options
    }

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

    private static func peerLeaf(_ metadata: sec_protocol_metadata_t) -> SecCertificate? {
        var leaf: SecCertificate?
        _ = sec_protocol_metadata_access_peer_certificate_chain(metadata) { certificate in
            if leaf == nil { leaf = sec_certificate_copy_ref(certificate).takeRetainedValue() }
        }
        return leaf
    }
}

/// One owned mutable buffer for the proof. The module hands this to the framer
/// instead of a second `Data`, so wiping it clears the only copy.
final class ProofToken {
    private var bytes: Data

    init(_ bytes: Data) {
        self.bytes = bytes
    }

    /// Transfers the one backing store: the token drops its reference before
    /// any byte is mutated, so the caller owns the original buffer.
    func take() -> Data {
        let value = bytes
        bytes = Data()
        return value
    }
}

/// Writes the 32 proof bytes before handing the socket to TLS, as the host's
/// bridge consumes them locally before it forwards anything to the Mac.
final class ProofFramer: NWProtocolFramerImplementation {
    static let label = "AppShare link proof"
    private static let definition = NWProtocolFramer.Definition(implementation: ProofFramer.self)
    private static let tokenKey = "token"
    private static let tlsKey = "tls"

    static func parameters(
        token: ProofToken,
        tls: NWProtocolTLS.Options,
        tcp: NWProtocolTCP.Options
    ) -> NWParameters {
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
            guard let token = framer.options[Self.tokenKey] as? ProofToken,
                  let tls = framer.options[Self.tlsKey] as? NWProtocolTLS.Options
            else {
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
            var proof = token.take()
            guard proof.count == 32 else {
                framer.markFailed(error: .posix(.EINVAL))
                return
            }
            framer.writeOutput(data: proof)
            proof.resetBytes(in: 0..<proof.count)
            framer.passThroughInput()
            framer.passThroughOutput()
            framer.markReady()
        }
        return .willMarkReady
    }

    func handleInput(framer: NWProtocolFramer.Instance) -> Int { 0 }
    func handleOutput(
        framer: NWProtocolFramer.Instance,
        message: NWProtocolFramer.Message,
        messageLength: Int,
        isComplete: Bool
    ) {}
    func wakeup(framer: NWProtocolFramer.Instance) {}
    func stop(framer: NWProtocolFramer.Instance) -> Bool { true }
    func cleanup(framer: NWProtocolFramer.Instance) {}
}

/// One authenticated duplex to the Mac. Frames are a 4-byte big-endian length
/// and that many bytes of UTF-8 JSON, in both directions.
final class LinkTransport {
    static let maxFrame = 4 * 1024 * 1024
    static let deadlineSeconds = 20.0
    private let connection: NWConnection
    private let queue: DispatchQueue
    private var buffer = Data()
    private let onFrame: (Data) -> Void
    private let onEnd: () -> Void
    private let stateLock = NSLock()
    private var closed = false

    private init(
        connection: NWConnection,
        queue: DispatchQueue,
        onFrame: @escaping (Data) -> Void,
        onEnd: @escaping () -> Void
    ) {
        self.connection = connection
        self.queue = queue
        self.onFrame = onFrame
        self.onEnd = onEnd
    }

    private final class OpenGate {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, Error>?
        private var settled: Result<Void, Error>?

        func wait() async throws {
            try await withCheckedThrowingContinuation { (next: CheckedContinuation<Void, Error>) in
                lock.lock()
                if let settled {
                    lock.unlock()
                    next.resume(with: settled)
                    return
                }
                continuation = next
                lock.unlock()
            }
        }

        @discardableResult
        func settle(_ result: Result<Void, Error>) -> Bool {
            lock.lock()
            guard settled == nil else {
                lock.unlock()
                return false
            }
            settled = result
            let next = continuation
            continuation = nil
            lock.unlock()
            next?.resume(with: result)
            return true
        }
    }

    static func open(
        port: UInt16,
        proof: ProofToken,
        expectedFingerprint: String,
        identity: SecIdentity,
        queue: DispatchQueue,
        onFrame: @escaping (Data) -> Void,
        onEnd: @escaping () -> Void
    ) async throws -> LinkTransport {
        let verification = LinkVerification()
        let tls = LinkTLS.options(
            identity: identity,
            expectedFingerprint: expectedFingerprint,
            verification: verification,
            queue: queue
        )
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        tcp.keepaliveInterval = 2
        tcp.keepaliveCount = 3
        let parameters = ProofFramer.parameters(token: proof, tls: tls, tcp: tcp)
        parameters.serviceClass = .interactiveVideo
        guard let endpointPort = NWEndpoint.Port(rawValue: port) else { throw LinkError.invalidRequest }
        let connection = NWConnection(
            host: NWEndpoint.Host("127.0.0.1"),
            port: endpointPort,
            using: parameters
        )
        let gate = OpenGate()
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                if verification.presented == nil {
                    connection.cancel()
                    gate.settle(.failure(LinkError.identityUnverified))
                } else if !verification.matched {
                    connection.cancel()
                    gate.settle(.failure(LinkError.identityMismatch))
                } else {
                    gate.settle(.success(()))
                }
            case .waiting(let error):
                // A pin mismatch arrives as waiting(-9808); a no-overlap ALPN as -9838.
                if isTerminal(error) {
                    connection.cancel()
                    gate.settle(.failure(classify(error, verification)))
                }
            case .failed(let error):
                connection.cancel()
                gate.settle(.failure(classify(error, verification)))
            case .cancelled:
                gate.settle(.failure(LinkError.closed))
            default:
                break
            }
        }
        // One monotonic deadline covers TCP, the proof and the whole TLS handshake.
        // It cancels only when it wins a still-pending open.
        queue.asyncAfter(deadline: .now() + deadlineSeconds) {
            if gate.settle(.failure(LinkError.timeout)) { connection.cancel() }
        }
        connection.start(queue: queue)
        try await gate.wait()
        if LinkTLS.negotiatedALPN(connection) != LinkTLS.alpn {
            connection.cancel()
            throw LinkError.alpnRefused
        }
        return LinkTransport(connection: connection, queue: queue, onFrame: onFrame, onEnd: onEnd)
    }

    // errSSLNetworkTimeout: the TLS stack gave up waiting on the peer.
    private static let networkTimeoutStatus: OSStatus = -9853

    private static func isTimeout(_ error: NWError) -> Bool {
        if case .posix(let code) = error, code == .ETIMEDOUT { return true }
        if case .tls(let status) = error, status == networkTimeoutStatus { return true }
        return String(describing: error).lowercased().contains("timed out")
    }

    private static func isTerminal(_ error: NWError) -> Bool {
        if isTimeout(error) { return true }
        if case .tls = error { return true }
        return false
    }

    private static func classify(_ error: NWError, _ verification: LinkVerification) -> LinkError {
        if isTimeout(error) { return .timeout }
        guard case .tls(let status) = error else { return .bridgeRefused }
        if status == -9838 { return .alpnRefused }
        switch verification.outcome {
        case .mismatch: return .identityMismatch
        case .noCertificate: return .identityUnverified
        case .match, .notRun: return .tlsFailed
        }
    }

    /// Starts the reader after open success is published. The owner installs the
    /// session first, so an immediate EOF reaches that handle.
    func start() {
        read()
    }

    func send(_ frame: Data) throws {
        guard frame.count <= Self.maxFrame else {
            close()
            onEnd()
            throw LinkError.tooLarge
        }
        var length = UInt32(frame.count).bigEndian
        var outbound = Data(bytes: &length, count: 4)
        outbound.append(frame)
        connection.send(content: outbound, completion: .contentProcessed { _ in })
    }

    func close() {
        stateLock.lock()
        let alreadyClosed = closed
        closed = true
        stateLock.unlock()
        if !alreadyClosed { connection.cancel() }
    }

    private func read() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, done, error in
            guard let self else { return }
            if let data { buffer.append(data) }
            while buffer.count >= 4 {
                let start = buffer.startIndex
                let header = [UInt8](buffer[start..<(start + 4)])
                let length = Int(header[0]) << 24 | Int(header[1]) << 16 | Int(header[2]) << 8 | Int(header[3])
                if length == 0 || length > Self.maxFrame {
                    close()
                    onEnd()
                    return
                }
                guard buffer.count >= 4 + length else { break }
                let frame = buffer.subdata(in: (start + 4)..<(start + 4 + length))
                buffer.removeFirst(4 + length)
                onFrame(frame)
            }
            if done || error != nil {
                onEnd()
                return
            }
            read()
        }
    }
}
