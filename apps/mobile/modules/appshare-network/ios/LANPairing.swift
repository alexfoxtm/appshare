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
        /// A nil pin is the typed code's first dial: the PAKE binds the Mac's
        /// key and the six-digit comparison is what the person trusts.
        case dial(pin: Data?, device: Data, sni: String, alpn: String, until: UInt64)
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
        /// The typed code's first step: only this phone's identity, before the
        /// Mac's key is known. Nil when no key can be had.
        let preflightCode: (Owner, UInt64) -> Void
        /// After TLS: admit the Mac the session proved, with its pin. False
        /// ends the attempt with the failure the store chose.
        let admitCode: (Owner, String, Data, UInt64) -> Bool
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
    private var code: String?
    private var pakeStart: PairingPAKE.DeviceStart?
    private var pakeFinish: PairingPAKE.DeviceFinish?
    private var macID = ""
    private var macPin = Data()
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

    /// The typed code. No pin yet: the Mac's key comes from the TLS session,
    /// and the PAKE plus the six-digit comparison prove it.
    init?(owner: Owner, code: String, ports: Ports, start: UInt64) {
        let budget = UInt64(PairingWire.comparisonReplyDeadline * 1e9)
        guard start <= UInt64.max - budget, code.count == 6,
              code.allSatisfy({ $0.isASCII && $0.isNumber }),
              Base64URL.decode(owner.tag)?.count == 12 else { return nil }
        self.owner = owner
        self.ports = ports
        self.deadline = start + budget
        self.code = code
    }

    func start() {
        guard phase == .idle else { return }
        phase = .preparing
        guard live() else { return }
        ports.alarm(owner, deadline)
        if let link {
            ports.preflight(owner, link.macID, deadline)
        } else {
            ports.preflightCode(owner, deadline)
        }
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
            guard phase == .preparing, digest.count == 32 else { return finish(.failed) }
            device = digest
            let now = ports.now()
            guard now < deadline else { return finish(.expired) }
            dialDeadline = now + min(deadline - now, UInt64(PairingWire.dialTimeout) * 1_000_000_000)
            phase = .dialing
            channelOpen = true
            ports.alarm(owner, dialDeadline)
            ports.channel(owner, .dial(pin: link?.pin, device: device, sni: PairingWire.serverName,
                                       alpn: PairingWire.pairingALPN, until: dialDeadline))
        case .ready(let tls):
            guard phase == .dialing,
                  tls.negotiatedALPN == PairingWire.pairingALPN,
                  SessionDialer.constantTimeEqual(tls.localSPKIHash, device) else { return finish(.failed) }
            if let link {
                guard SessionDialer.constantTimeEqual(tls.leafSPKIHash, link.pin) else { return finish(.failed) }
                sendProof(link, tls)
            } else {
                guard tls.leafSPKIHash.count == 32 else { return finish(.failed) }
                macPin = tls.leafSPKIHash
                macID = MacID.make(fingerprint: macPin)
                guard ports.admitCode(owner, macID, macPin, deadline) else { return finish(.failed) }
                sendCode(tls)
            }
        case .proofSent:
            guard phase == .sending else { return finish(.failed) }
            phase = .comparing
            // The typed code's six digits come from the Mac's PAKE answer,
            // not from the request, so they wait for it.
            guard pakeStart == nil else { return }
            let id = UUID()
            promptID = id
            let digits = PairingCompareCode.code(macProof: expected)
            ports.prompt(owner, .compare(id, PairingCompareCode.runs(digits)))
        case .answer(let id, let match):
            guard phase == .comparing, promptID == id else { return }
            promptID = nil
            guard match else { return finish(.declined) }
            var proof: Data?
            if let pakeFinish { proof = pakeFinish.deviceProof }
            let proofBytes = proof
            guard let frame = Self.request(PairCompareAnswer(
                accepted: true, proof: proofBytes.map(Base64URL.encode))), live() else { return finish(.failed) }
            // Read the range before wiping: passing proof's own indices into
            // its mutating reset overlaps the two accesses to proof.
            if let count = proof?.count { proof?.resetBytes(in: 0..<count) }
            phase = .answering
            mayHaveGranted = true
            ports.channel(owner, .sendAnswer(frame))
            // The typed code's PAKE answer already used the first read; arm
            // the one for the Mac's final kind 20.
            if pakeFinish != nil { ports.channel(owner, .readExactly(1)) }
            ports.prompt(owner, .waiting)
        case .answerSent:
            guard phase == .answering else { return finish(.failed) }
            phase = .waiting
            queueIfReady()
        case .received(let data):
            // An old host can grant on D alone. Even a partial unsolicited reply
            // must not become acceptable because a tap arrived while reading it.
            let awaitingPake = phase == .comparing && pakeStart != nil && pakeFinish == nil
            guard phase == .answering || phase == .waiting || awaitingPake, pending == nil else {
                mayHaveGranted = true
                return finish(.failed)
            }
            if let length = bodyLength {
                guard data.count == length else { return finish(.failed) }
                if awaitingPake {
                    receivedKind = false
                    bodyLength = nil
                    return receivePake(data)
                }
                guard let record = verified(data) else { return finish(.failed) }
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

    /// The typed code's first message: Ya, with no proof yet. The Mac answers
    /// with Yb; the six digits and the device's proof follow from it.
    private func sendCode(_ tls: TLS) {
        guard let code,
              let start = PairingPAKE.deviceStart(
                code: code,
                context: .init(deviceFingerprint: tls.localSPKIHash, macFingerprint: tls.leafSPKIHash)
              ) else { return finish(.failed) }
        pakeStart = start
        let request = PairRequest(method: PairRequest.code, proof: "", name: "Device", model: nil,
                                  compare: true, pake: Base64URL.encode(start.message))
        guard var frame = Self.request(request), live() else { return finish(.failed) }
        defer { frame.resetBytes(in: frame.indices) }
        phase = .sending
        ports.alarm(owner, deadline)
        ports.channel(owner, .sendProof(frame))
        ports.channel(owner, .readExactly(1))
    }

    private func verified(_ body: Data) -> Record? {
        let id = link?.macID ?? macID
        let pin = link?.pin ?? macPin
        guard !id.isEmpty, pin.count == 32, Self.successShape(body),
              let result = Wire.decode(PairResult.self, from: body),
              result.ok, result.compared == true, result.macID == id,
              let key = result.recognitionKey.flatMap(Base64URL.decode), key.count == 32,
              LANRecognitionTag.matches(owner.tag, recognitionKey: key),
              var proof = result.proof.flatMap(Base64URL.decode) else { return nil }
        defer { proof.resetBytes(in: proof.indices) }
        guard proof.count == 32, SessionDialer.constantTimeEqual(proof, expected) else { return nil }
        let clean = (result.name ?? "").components(separatedBy: .controlCharacters)
            .joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let name = clean.isEmpty || clean.utf8.count > 256 ? "Mac" : String(clean.prefix(64))
        return Record(macID: id, name: name, pin: pin, deviceDigest: device, recognitionKey: key)
    }

    /// The typed code's first kind 20: the Mac's PAKE message, or a refusal.
    private func receivePake(_ body: Data) {
        guard let result = Wire.decode(PairResult.self, from: body) else { return finish(.failed) }
        if !result.ok {
            if result.reason == PairResult.pake, let start = pakeStart,
               let message = result.pake.flatMap(Base64URL.decode),
               let fin = PairingPAKE.deviceFinish(start, macMessage: message) {
                pakeFinish = fin
                expected = fin.macProof
                let id = UUID()
                promptID = id
                ports.prompt(owner, .compare(id, PairingCompareCode.runs(fin.compareCode)))
                return
            }
            if result.reason == PairResult.declined { return finish(.declined) }
            if result.reason == "expired" { return finish(.expired) }
            return finish(.failed)
        }
        // An ok before the PAKE answer is not a grant this device can verify.
        finish(.failed)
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
        pakeStart = nil
        pakeFinish = nil
        macPin.resetBytes(in: macPin.indices)
        expected.resetBytes(in: expected.indices)
        ports.alarm(owner, nil)
        ports.prompt(owner, .clear)
        closeChannel()
        if case .saved = result { ports.release(owner, result) }
        else { ports.release(owner, mayHaveGranted ? .unconfirmed : result) }
    }
}
