import Foundation

/// One accepted scan. All events, cancellation, replacement, Forget and commit admission
/// run on the same serial store executor. Ports enqueue callbacks, never reenter inline.
final class LANPairing {
    struct Owner: Equatable {
        let attempt, observation: UUID
        let tag: String
    }

    struct TLS {
        let negotiatedALPN: String
        let localSPKIHash, leafSPKIHash: Data
    }

    struct Record {
        let macID, name: String
        let pin, deviceDigest, recognitionKey: Data
    }

    enum Channel {
        case dial(pin: Data, device: Data, sni: String, alpn: String, until: UInt64)
        case sendProof(Data), sendAnswer(Data), readExactly(Int), close
    }

    enum Prompt {
        case compare(UUID, [String]), waiting, clear
    }

    enum Outcome {
        case saved(String), cancelled, declined, expired, failed, unconfirmed
    }

    struct Ports {
        let now: () -> UInt64  // Monotonic nanoseconds.
        let alarm: (Owner, UInt64?) -> Void
        // Exact presentation, bound Wi-Fi lease (including r), key and store generations.
        let current: (Owner) -> Bool
        let preflight: (Owner, String, UInt64) -> Void
        let channel: (Owner, Channel) -> Void
        let prompt: (Owner, Prompt) -> Void
        let enqueueCommit: (Owner) -> Void
        // Recheck generations, route, key, conflicts and deadline at admission. True
        // means atomic write, validated read-back and publication all succeeded.
        let commit: (Owner, Record, UInt64) -> Bool
        let release: (Owner, Outcome) -> Void
    }

    enum Event {
        case prepared(deviceDigest: Data), ready(TLS), proofSent
        case answer(prompt: UUID, match: Bool), answerSent
        case received(Data), eof, failed, alarm, cancel, commitReady
    }

    private enum Phase { case idle, preparing, dialing, sending, comparing, answering, waiting, queued, done }
    private let owner: Owner
    private let ports: Ports
    private let deadline: UInt64
    private var dialDeadline: UInt64 = 0
    private var phase = Phase.idle
    private var link: LANPairLink?
    private var device = Data()
    private var expected = Data()
    private var promptID: UUID?
    private var receivedKind = false
    private var bodyLength: Int?
    private var pending: Record?
    private var mayHaveGranted = false
    private var channelOpen = false

    init?(owner: Owner, qr: Data, ports: Ports, start: UInt64) {
        let budget = UInt64(PairingWire.comparisonReplyDeadline * 1e9)
        guard start <= UInt64.max - budget, let link = LANPairLink(qr),
              Base64URL.decode(owner.tag)?.count == 12 else { return nil }
        self.owner = owner
        self.ports = ports
        self.deadline = start + budget
        self.link = link
    }

    func start() {
        guard phase == .idle, let link else { return }
        phase = .preparing
        guard live() else { return }
        ports.alarm(owner, deadline)
        ports.preflight(owner, link.macID, deadline)
    }

    func receive(_ event: Event, from source: Owner) {
        guard source == owner, phase != .done else { return }
        if case .cancel = event { return finish(.cancelled) }
        guard phase != .idle, live() else { return }
        switch event {
        case .cancel, .alarm: return // live() applies the current deadline, including stale dial alarms.
        case .failed: finish(expected.isEmpty ? .failed : .unconfirmed)
        case .eof:
            if pending == nil { finish(expected.isEmpty ? .failed : .unconfirmed) }
        case .prepared(let digest):
            guard phase == .preparing, let link, digest.count == 32 else { return finish(.failed) }
            device = digest
            let now = ports.now()
            guard now < deadline else { return finish(.expired) }
            dialDeadline = now + min(deadline - now, UInt64(PairingWire.dialTimeout) * 1_000_000_000)
            phase = .dialing
            channelOpen = true
            ports.alarm(owner, dialDeadline)
            ports.channel(owner, .dial(pin: link.pin, device: device, sni: PairingWire.serverName,
                                       alpn: PairingWire.pairingALPN, until: dialDeadline))
        case .ready(let tls):
            guard phase == .dialing, let link,
                  tls.negotiatedALPN == PairingWire.pairingALPN,
                  SessionDialer.constantTimeEqual(tls.localSPKIHash, device),
                  SessionDialer.constantTimeEqual(tls.leafSPKIHash, link.pin) else { return finish(.failed) }
            sendProof(link, tls)
        case .proofSent:
            guard phase == .sending else { return finish(.failed) }
            phase = .comparing
            let id = UUID()
            promptID = id
            let digits = PairingCompareCode.code(macProof: expected)
            ports.prompt(owner, .compare(id, PairingCompareCode.runs(digits)))
        case .answer(let id, let match):
            guard phase == .comparing, promptID == id else { return }
            promptID = nil
            guard match else { return finish(.declined) }
            guard let frame = Self.request(PairCompareAnswer(accepted: true)), live() else { return finish(.failed) }
            phase = .answering
            mayHaveGranted = true
            ports.channel(owner, .sendAnswer(frame))
            ports.prompt(owner, .waiting)
        case .answerSent:
            guard phase == .answering else { return finish(.failed) }
            phase = .waiting
            queueIfReady()
        case .received(let data):
            // An old host can grant on D alone. Even a partial unsolicited reply
            // must not become acceptable because a tap arrived while reading it.
            guard phase == .answering || phase == .waiting, pending == nil else {
                mayHaveGranted = true
                return finish(.failed)
            }
            if let length = bodyLength {
                guard data.count == length, let record = verified(data) else { return finish(.failed) }
                pending = record
                queueIfReady()
            } else if !receivedKind {
                guard data.count == 1, data.first == PairingWireKind.pairResult.rawValue else { return finish(.failed) }
                receivedKind = true
                ports.channel(owner, .readExactly(StreamHeader.length - 1))
            } else {
                guard data.count == StreamHeader.length - 1, data[data.startIndex + 8] == 0,
                      let h = StreamFrame.parseHeader(Data([PairingWireKind.pairResult.rawValue]) + data),
                      h.timestamp.isFinite, (1...StreamHeader.maxPairingPayload).contains(h.payloadLength)
                else { return finish(.failed) }
                bodyLength = h.payloadLength
                ports.channel(owner, .readExactly(h.payloadLength))
            }
        case .commitReady:
            guard phase == .queued, let record = pending else { return finish(.failed) }
            let saved = ports.commit(owner, record, deadline)
            finish(saved ? .saved(record.macID) : .unconfirmed)
        }
    }

    private func live() -> Bool {
        guard ports.current(owner) else { finish(.cancelled); return false }
        guard ports.now() < (phase == .dialing ? dialDeadline : deadline) else {
            finish(.expired)
            return false
        }
        return true
    }

    private static func request<T: Encodable>(_ message: T) -> Data? {
        var payload = Wire.encode(message)
        defer { payload.resetBytes(in: payload.indices) }
        guard !payload.isEmpty, payload.count <= StreamHeader.maxPairingPayload else { return nil }
        return StreamFrame.serialize(kind: PairingWireKind.pairRequest.rawValue, payload: payload, timestamp: 0)
    }

    private func sendProof(_ link: LANPairLink, _ tls: TLS) {
        var proof = PairingProof.deviceProof(key: link.key, deviceFingerprint: tls.localSPKIHash,
                                             macFingerprint: tls.leafSPKIHash)
        defer { proof.resetBytes(in: proof.indices) }
        expected = PairingProof.macProof(key: link.key, macFingerprint: tls.leafSPKIHash,
                                        deviceFingerprint: tls.localSPKIHash)
        let request = PairRequest(method: PairRequest.qr, proof: Base64URL.encode(proof),
                                  name: "Device", model: nil, compare: true)
        guard var frame = Self.request(request), live() else { return finish(.failed) }
        defer { frame.resetBytes(in: frame.indices) }
        phase = .sending
        ports.alarm(owner, deadline)
        ports.channel(owner, .sendProof(frame))
        ports.channel(owner, .readExactly(1))
    }

    private func verified(_ body: Data) -> Record? {
        guard let link, Self.successShape(body), let result = Wire.decode(PairResult.self, from: body),
              result.ok, result.compared == true, result.macID == link.macID,
              let key = result.recognitionKey.flatMap(Base64URL.decode), key.count == 32,
              LANRecognitionTag.matches(owner.tag, recognitionKey: key),
              var proof = result.proof.flatMap(Base64URL.decode) else { return nil }
        defer { proof.resetBytes(in: proof.indices) }
        guard proof.count == 32, SessionDialer.constantTimeEqual(proof, expected) else { return nil }
        let clean = (result.name ?? "").components(separatedBy: .controlCharacters)
            .joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let name = clean.isEmpty || clean.utf8.count > 256 ? "Mac" : String(clean.prefix(64))
        return Record(macID: link.macID, name: name, pin: link.pin, deviceDigest: device, recognitionKey: key)
    }

    // JSONDecoder can collapse duplicate keys. Admit only the flat success grammar
    // before decoding, including a strict comma boundary and no refusal fields.
    private static func successShape(_ body: Data) -> Bool {
        guard String(data: body, encoding: .utf8) != nil else { return false }
        var bytes = body[...]
        func skipSpace() {
            while let b = bytes.first, [9, 10, 13, 32].contains(b) { bytes.removeFirst() }
        }
        func take(_ byte: UInt8) -> Bool {
            skipSpace()
            guard bytes.first == byte else { return false }
            bytes.removeFirst()
            return true
        }
        func string() -> String? {
            skipSpace()
            let start = bytes.startIndex
            guard take(34) else { return nil }
            while let b = bytes.first {
                bytes.removeFirst()
                if b == 34 { return Wire.decode(String.self, from: Data(body[start..<bytes.startIndex])) }
                if b == 92 {
                    guard !bytes.isEmpty else { return nil }
                    bytes.removeFirst()
                }
            }
            return nil
        }
        var keys: Set<String> = []
        guard take(123) else { return false }
        repeat {
            guard let key = string(), keys.insert(key).inserted, take(58) else { return false }
            skipSpace()
            switch key {
            case "ok", "compared":
                guard bytes.starts(with: "true".utf8) else { return false }
                bytes.removeFirst(4)
            case "macID", "recognitionKey", "proof", "name":
                guard string() != nil else { return false }
            default: return false
            }
        } while take(44)
        guard take(125) else { return false }
        skipSpace()
        return bytes.isEmpty
    }

    private func queueIfReady() {
        guard phase == .waiting, pending != nil, live() else { return }
        phase = .queued
        closeChannel()
        link = nil
        expected.resetBytes(in: expected.indices)
        ports.enqueueCommit(owner)
    }

    private func closeChannel() {
        guard channelOpen else { return }
        channelOpen = false
        ports.channel(owner, .close)
    }

    private func finish(_ result: Outcome) {
        guard phase != .done else { return }
        phase = .done
        promptID = nil
        link = nil
        pending = nil
        expected.resetBytes(in: expected.indices)
        ports.alarm(owner, nil)
        ports.prompt(owner, .clear)
        closeChannel()
        if case .saved = result { ports.release(owner, result) }
        else { ports.release(owner, mayHaveGranted ? .unconfirmed : result) }
    }
}
