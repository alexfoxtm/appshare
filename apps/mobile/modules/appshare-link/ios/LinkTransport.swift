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

enum LinkTLS {
    static let serverName = "appshare"
    static let alpn = "appshare-rpc/1"

    static func options(
        identity: SecIdentity,
        expectedFingerprint: String,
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
                complete(false)
                return
            }
            complete(LinkConstantTime.equal(fingerprint, expectedFingerprint))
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

/// Writes the 32 proof bytes before handing the socket to TLS, as the host's
/// bridge consumes them locally before it forwards anything to the Mac.
final class ProofFramer: NWProtocolFramerImplementation {
    static let label = "AppShare link proof"
    private static let definition = NWProtocolFramer.Definition(implementation: ProofFramer.self)
    private static let tokenKey = "token"
    private static let tlsKey = "tls"

    static func parameters(
        token: Data,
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
            guard let token = framer.options[Self.tokenKey] as? Data, token.count == 32,
                  let tls = framer.options[Self.tlsKey] as? NWProtocolTLS.Options
            else {
                framer.markFailed(error: .posix(.EINVAL))
                return
            }
            do {
                try framer.prependApplicationProtocol(options: tls)
            } catch {
                framer.markFailed(error: .posix(.EPROTO))
                return
            }
            framer.writeOutput(data: token)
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
    private static let maxFrame = 4 * 1024 * 1024
    private let connection: NWConnection
    private let queue: DispatchQueue
    private var buffer = Data()
    private let onFrame: (Data) -> Void
    private let onEnd: () -> Void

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

    static func open(
        port: UInt16,
        proof: Data,
        expectedFingerprint: String,
        identity: SecIdentity,
        queue: DispatchQueue,
        onFrame: @escaping (Data) -> Void,
        onEnd: @escaping () -> Void
    ) async throws -> LinkTransport {
        let tls = LinkTLS.options(identity: identity, expectedFingerprint: expectedFingerprint, queue: queue)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        tcp.keepaliveInterval = 2
        tcp.keepaliveCount = 3
        tcp.connectionTimeout = 10
        let parameters = ProofFramer.parameters(token: proof, tls: tls, tcp: tcp)
        parameters.serviceClass = .interactiveVideo
        guard let endpointPort = NWEndpoint.Port(rawValue: port) else { throw LinkError.invalidRequest }
        let connection = NWConnection(
            host: NWEndpoint.Host("127.0.0.1"),
            port: endpointPort,
            using: parameters
        )
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            var settled = false
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if !settled { settled = true; continuation.resume() }
                case .failed, .cancelled:
                    if !settled { settled = true; continuation.resume(throwing: LinkError.bridgeRefused) }
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
        if LinkTLS.negotiatedALPN(connection) != LinkTLS.alpn {
            connection.cancel()
            throw LinkError.alpnRefused
        }
        let transport = LinkTransport(connection: connection, queue: queue, onFrame: onFrame, onEnd: onEnd)
        transport.read()
        return transport
    }

    func send(_ frame: Data) {
        var length = UInt32(frame.count).bigEndian
        var outbound = Data(bytes: &length, count: 4)
        outbound.append(frame)
        connection.send(content: outbound, completion: .contentProcessed { _ in })
    }

    func close() {
        connection.cancel()
    }

    private func read() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, done, error in
            guard let self else { return }
            if let data { buffer.append(data) }
            while buffer.count >= 4 {
                let header = [UInt8](buffer.prefix(4))
                let length = Int(header[0]) << 24 | Int(header[1]) << 16 | Int(header[2]) << 8 | Int(header[3])
                if length == 0 || length > Self.maxFrame {
                    connection.cancel()
                    onEnd()
                    return
                }
                if buffer.count < 4 + length { break }
                let frame = buffer.subdata(in: 4..<(4 + length))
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
