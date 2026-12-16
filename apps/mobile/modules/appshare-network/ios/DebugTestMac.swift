#if DEBUG
import Foundation
import Network

// r13 fake-Mac lane only. A DEBUG-only loopback door for the simulator: the
// home QR (appshare://pair?…) is pasted in, the pinned TLS pairing exchange
// runs against 127.0.0.1, and the Mac ID's port is kept so the Mirror dial can
// reach the same host. Every entry point here is compiled only in a Debug
// configuration (`#if DEBUG`), and nothing in this file runs unless the saved
// test Mac is asked for. The production link refusal (appshare://pair through
// the OS) is untouched: this is an in-app field.
//
// Security shape of the test door:
// - It is loopback only (`NWEndpoint.Host.ipv4(.loopback)`), never another host.
// - TLS 1.3, pinned to the link's `k` exactly as the home door: the same
//   `SessionDialer.tlsOptions` verify block, this device's Keychain identity,
//   SNI "appshare", ALPN "appshare-pair/1" (pairing) or "appshare/1" (session).
// - The QR secret is the same one-use secret; it is never logged, never stored,
//   and is wiped after the link is built.
// - The saved record carries the Mac's real returned recognition key, so the
//   normal Bonjour path would still resolve it if the Mac ever advertised.
// - No AppShare identity, pairing, keychain item or pasteboard of the owner is
//   touched: the app runs in its own simulator container.
enum DebugTestMac {
    private static var defaults: UserDefaults { .standard }
    private static let portPrefix = "AppShare.r13TestMac.port."
    private static let idsKey = "AppShare.r13TestMacIDs"

    /// The loopback port saved for `macID`, if this lane paired it.
    static func port(for macID: String) -> UInt16? {
        guard MacID.isWellFormed(macID) else { return nil }
        let value = defaults.integer(forKey: portPrefix + macID)
        guard (1...65535).contains(value) else { return nil }
        return UInt16(value)
    }

    private static func remember(macID: String, port: UInt16) {
        guard MacID.isWellFormed(macID) else { return }
        defaults.set(Int(port), forKey: portPrefix + macID)
        var ids = defaults.stringArray(forKey: idsKey) ?? []
        ids.removeAll { $0 == macID }
        ids.append(macID)
        defaults.set(Array(ids.suffix(8)), forKey: idsKey)
    }

    /// Forgets every test Mac this lane saved (the pairing store is separate).
    static func forget() {
        for id in defaults.stringArray(forKey: idsKey) ?? [] {
            defaults.removeObject(forKey: portPrefix + id)
        }
        defaults.removeObject(forKey: idsKey)
    }

    /// Parses the home QR: its pin, one-use secret and port, plus a node ID the
    /// loopback door names itself. Nil unless the link is the regular Pair
    /// Device QR with a usable port.
    static func parseHomeLink(_ text: String) -> (link: EmbeddedPairLink, macID: String, port: UInt16)? {
        let data = Data(text.utf8)
        guard let qr = LANPairLink(data) else { return nil }
        var port: UInt16?
        for item in text.dropFirst("appshare://pair?".count).split(separator: "&", omittingEmptySubsequences: false) {
            let parts = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0] == "p" else { continue }
            guard port == nil, let value = UInt16(parts[1]), value > 0, String(value) == parts[1] else { return nil }
            port = value
        }
        guard let port else { return nil }
        var secret = qr.key.withUnsafeBytes { Data($0) }
        defer { secret.resetBytes(in: secret.indices) }
        guard let link = EmbeddedPairLink(testNode: "r13test-" + qr.macID, fingerprint: qr.pin, secret: secret)
        else { return nil }
        remember(macID: qr.macID, port: port)
        return (link, qr.macID, port)
    }

    /// The loopback pairing channel for a test link, or nil for any other link
    /// (the production engine dial then runs unchanged).
    static func openPairingChannel(module: AppShareNetworkModule, link: EmbeddedPairLink,
                                   attempt: Int) async throws -> (any PairingChannel)? {
        guard link.node.hasPrefix("r13test-") else { return nil }
        let macID = String(link.node.dropFirst("r13test-".count))
        guard let port = port(for: macID) else { throw DialError.bridgeUnavailable }
        let identity = try module.debugMintIdentity(attempt: attempt)
        return try await DebugLoopbackPairingChannel.open(port: port, pin: link.fingerprint,
                                                          identity: identity, timeout: PairingWire.wholeDial)
    }

    /// The safe JS reply for one pairing outcome (the same envelope shape the
    /// production scan resolves): a saved Mac ID or a safe failure code.
    static func reply(_ text: String) -> [String: String] {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ["status": "failed", "code": "invalid-request"]
        }
        if object["ok"] as? Bool == true, let macId = object["appId"] as? String {
            return ["status": "saved", "macId": macId]
        }
        let code = object["error"] as? String ?? "unconfirmed"
        return ["status": "failed", "code": code]
    }
}

/// The pinned pairing channel over a direct loopback TCP connection. It speaks
/// exactly the production channel's contract (`PairingChannel`): one kind 19
/// out, one kind 20 back, TLS 1.3 pinned to the link key with this device's
/// identity. No bridge and no proof preamble: the host is reached directly.
final class DebugLoopbackPairingChannel: PairingChannel, @unchecked Sendable {
    enum ChannelError: Error { case malformed, transport(Error) }

    let tlsPin: Data
    let deviceFingerprint: Data
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var closed = false

    private init(connection: NWConnection, pin: Data, fingerprint: Data, queue: DispatchQueue) {
        self.connection = connection
        self.tlsPin = pin
        self.deviceFingerprint = fingerprint
        self.queue = queue
    }

    static func open(port: UInt16, pin: Data, identity: RemoteIdentity,
                     timeout: TimeInterval) async throws -> DebugLoopbackPairingChannel {
        guard pin.count == 32, let endpointPort = NWEndpoint.Port(rawValue: port) else {
            throw DialError.bridgeUnavailable
        }
        let queue = DispatchQueue(label: "dev.appshare.debug-pairing-tls")
        let verification = Verification()
        let tls = SessionDialer.tlsOptions(identity: identity, pin: pin, verification: verification,
                                          alpn: PairingWire.pairingALPN, requireChallenge: true, queue: queue)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = .init(PairingWire.dialTimeout)
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.includePeerToPeer = false
        parameters.preferNoProxies = true
        parameters.serviceClass = .interactiveVideo
        let connection = NWConnection(host: .ipv4(.loopback), port: endpointPort, using: parameters)
        let channel = DebugLoopbackPairingChannel(connection: connection, pin: pin,
                                                  fingerprint: identity.fingerprint, queue: queue)
        try await channel.waitReady(timeout: timeout, verification: verification)
        return channel
    }

    /// Waits for the TLS handshake, bounded by `timeout` and by task cancellation.
    /// Ready is not trust: the pin must have matched and the ALPN must be the
    /// pairing protocol before the channel is handed out.
    private func waitReady(timeout: TimeInterval, verification: Verification) async throws {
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
                    connection.stateUpdateHandler = { [connection] state in
                        switch state {
                        case .ready:
                            guard verification.matched, verification.presented != nil else {
                                settler.settle(.failure(DialError.tlsFailed))
                                return
                            }
                            guard SessionDialer.negotiatedALPN(connection) == PairingWire.pairingALPN else {
                                settler.settle(.failure(DialError.alpnMismatch))
                                return
                            }
                            settler.settle(.success(()))
                        case .waiting(let error):
                            if case .tls = error { settler.settle(.failure(DialError.tlsFailed)) }
                        case .failed:
                            settler.settle(.failure(DialError.tlsFailed))
                        case .cancelled:
                            settler.settle(.failure(DialError.cancelled))
                        default:
                            break
                        }
                    }
                    queue.asyncAfter(deadline: .now() + timeout) { [connection] in
                        if settler.settleTimeout(DialError.timeout) { connection.cancel() }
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

    /// One exact read, raced against its deadline; cancellation cancels the
    /// connection, which completes the held receive.
    private func receiveExactly(_ count: Int, deadline: TimeInterval) async throws -> Data {
        try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask {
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
    }

    deinit { close() }
}
#endif
