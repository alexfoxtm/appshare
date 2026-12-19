import Foundation

// Ported from AppShare's Apache-2.0 sources at 612a9efd5acbb0de3a5f366f1fd5fa4bd4728e02:
//   vendor/sill/Sources/StreamProtocol/StreamMessage.swift (header, kinds)
//   vendor/sill/Sources/StreamProtocol/Remote.swift (PairRequest,
//     PairCompareAnswer, PairResult)
//   vendor/sill/Sources/StreamProtocol/Compatibility.swift (Hello,
//     SillProtocol.current)
//   vendor/sill/Sources/StreamProtocol/RemoteTLS.swift (ALPNs, timeouts)
//   vendor/sill/iOSClient/RemoteDialPolicy.swift (deadlines)
//   vendor/sill/Sources/StreamProtocol/Switcher.swift (`Wire`: plain JSON)
// See this module's README for the notice.
//
// Wire shared by the pairing exchange and the session hello. The 14-byte
// big-endian header (kind(1) timestamp(8, Double) isKeyframe(1)
// payloadLength(4)) precedes every payload; JSON payloads use plain
// JSONEncoder/Decoder exactly as upstream `Wire`.
//
// No Expo import, so the simulator-SDK typecheck covers this file.

// MARK: - Transport constants

/// The wire constants both doors share. Public: the mirror transport and the
/// pairing exchange agree on these with the host, so they are part of the
public enum PairingWire {
    /// A session: the catalog, frames and input. Offered exactly once per
    /// session connection; pairing never offers it.
    public static let sessionALPN = "appshare/1"
    /// Pairing: exactly one kind 19 from the device and one kind 20 back,
    /// then close. Offered exactly once per pairing connection.
    public static let pairingALPN = "appshare-pair/1"
    /// What a host offers, both doors, for good (the compatibility floor).
    public static let serverALPNs = [sessionALPN, pairingALPN]
    /// The SNI every client sends, so no dynamic name crosses in clear.
    public static let serverName = "appshare"
    /// A device's TCP connect timeout for one attempt, seconds.
    public static let dialTimeout = 10
    /// Attempts start this far apart, or at once when the one before fails.
    public static let stagger = 1.0
    /// The whole dial gives up after this.
    public static let wholeDial = 20.0
    /// A pairing connection's kind 20 must follow its kind 19 within this.
    public static let pairingReplyDeadline = 15.0
    /// The same for a proof sent with `compare`: a Mac that compares holds
    /// kind 20 until its person accepts (up to 60 s), so the device waits a
    /// little longer than that.
    public static let comparisonReplyDeadline = 75.0

    /// The one bounded `busy` backoff before the single fresh-dial retry.
    /// Upstream (`StreamClient+Remote`) waits `max(0.2, min(retryAfter ?? 1,
    /// 10))`: the hint when the host gives one, one second when it does not,
    /// clamped to 0.2–10 s so a busy host is not hit twice in a row.
    public static func busyBackoff(retryAfter: Double?) -> TimeInterval {
        max(0.2, min(retryAfter ?? 1, 10))
    }

    /// The protocol generation of the first public build, frozen with it.
    public static let wireVersion = 1
}

/// Monotonic clock for pairing budgets (immune to wall-clock steps).
/// Every deadline in the pairing path derives from this, never from `Date()`.
enum PairingClock {
    /// Monotonic nanoseconds.
    static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    /// Elapsed seconds since `start` on the monotonic clock.
    static func elapsed(since start: UInt64) -> TimeInterval {
        let now = now()
        guard now >= start else { return 0 }
        return TimeInterval(now - start) / 1_000_000_000
    }
}

// MARK: - Message kinds (subset this module speaks)

/// Wire kinds this module uses. Session kinds 0/1/2/8/9/216 belong to the
/// mirror transport (A2); only the hello it sends first lives here.
enum PairingWireKind: UInt8 {
    case pairRequest = 19
    case pairResult = 20
    case hello = 23
}

// MARK: - Framing

/// The 14-byte header of every message on the wire.
struct StreamHeader {
    static let length = 14
    /// Pairing payloads are bounded (the host refuses larger ones).
    static let maxPairingPayload = 4096

    var kind: UInt8
    var timestamp: Double
    var isKeyframe: Bool
    var payloadLength: Int
}

enum StreamFrame {
    /// kind(1) + timestamp bits(8, BE) + isKeyframe(1) + length(4, BE) + payload.
    static func serialize(kind: UInt8, payload: Data,
                          timestamp: Double = Date().timeIntervalSince1970) -> Data {
        var d = Data(capacity: StreamHeader.length + payload.count)
        d.append(kind)
        var ts = timestamp.bitPattern.bigEndian
        d.append(Data(bytes: &ts, count: 8))
        d.append(0)
        var len = UInt32(payload.count).bigEndian
        d.append(Data(bytes: &len, count: 4))
        d.append(payload)
        return d
    }

    static func parseHeader(_ data: Data) -> StreamHeader? {
        guard data.count >= StreamHeader.length else { return nil }
        let kind = data[data.startIndex]
        let ts = data.withUnsafeBytes { ptr -> Double in
            var raw: UInt64 = 0
            withUnsafeMutableBytes(of: &raw) { out in
                ptr.baseAddress.map { out.copyMemory(from: UnsafeRawBufferPointer(start: $0.advanced(by: 1), count: 8)) }
            }
            return Double(bitPattern: UInt64(bigEndian: raw))
        }
        let key = data[data.startIndex + 9] == 1
        let len: UInt32 = data.withUnsafeBytes { ptr in
            var raw: UInt32 = 0
            withUnsafeMutableBytes(of: &raw) { out in
                ptr.baseAddress.map { out.copyMemory(from: UnsafeRawBufferPointer(start: $0.advanced(by: 10), count: 4)) }
            }
            return UInt32(bigEndian: raw)
        }
        return StreamHeader(kind: kind, timestamp: ts, isKeyframe: key, payloadLength: Int(len))
    }
}

/// JSON payloads. Everything here is small and infrequent.
enum Wire {
    static func encode<T: Encodable>(_ value: T) -> Data {
        (try? JSONEncoder().encode(value)) ?? Data()
    }
    static func decode<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        try? JSONDecoder().decode(type, from: data)
    }
}

/// Framed messages with the pairing payload bound. The host refuses larger
/// kind-19 payloads; the client never sends them.
enum WireFrame {
    enum FrameError: Error { case tooLarge }

    static func encode(kind: UInt8, payload: Data) throws -> Data {
        guard payload.count <= StreamHeader.maxPairingPayload else { throw FrameError.tooLarge }
        return StreamFrame.serialize(kind: kind, payload: payload)
    }
}

// MARK: - Pairing messages

/// Kind 19: the device's one message on a pairing connection.
struct PairRequest: Codable, Sendable {
    /// 1. A host answers any other generation `closed`, with no try counted.
    var v: Int
    /// "qr" for a scanned link, "code" for the typed 6 digits (PairingPAKE):
    /// six digits are too few to be a key, so the code path never HMACs them.
    var method: String
    /// base64url(proof_D).
    var proof: String
    /// This device's display name; the Mac applies SafeText.
    var name: String
    /// The hardware identifier, e.g. "iPad14,1".
    var model: String?
    /// True: this device shows the comparison's six digits and waits for its
    /// person to accept them. A Mac that knows the field then holds kind 20
    /// until both people accept the same digits (`PairResult.compared`).
    var compare: Bool?
    /// "code" only: base64url(Ya), the device's first PAKE message. The six
    /// digits never become a key a transcript can be ground against.
    var pake: String?

    init(v: Int = PairingWire.wireVersion, method: String, proof: String,
         name: String, model: String?, compare: Bool? = nil, pake: String? = nil) {
        self.v = v; self.method = method; self.proof = proof
        self.name = name; self.model = model; self.compare = compare; self.pake = pake
    }

    static let qr = "qr"
    static let code = "code"
}

/// Kind 19's second frame, only after one sent with `compare`: this device's
/// person accepted the six digits (Codes Match). The Mac holds its grant
/// until it has this and its own person's Trust for the same connection; a
/// device whose person declines just closes the connection.
struct PairCompareAnswer: Codable, Sendable, Equatable {
    var v: Int
    var accepted: Bool
    /// "code" only: base64url(proof_D), the device's PAKE confirmation,
    /// sent with Codes Match. Absent for the QR.
    var proof: String?

    init(v: Int = PairingWire.wireVersion, accepted: Bool, proof: String? = nil) {
        self.v = v; self.accepted = accepted; self.proof = proof
    }
}

/// Kind 20: the Mac's answer to kind 19. The Mac closes the connection after
/// sending it.
struct PairResult: Codable, Sendable {
    var ok: Bool
    /// ok: base64url(proof_M), checked by the device before it saves anything.
    var proof: String?
    /// ok: the Mac ID. The device checks it equals the ID derived from the
    /// session pin; a result naming any other ID saves nothing.
    var macID: String?
    /// ok: the Mac's name.
    var name: String?
    /// ok: base64url of 32 bytes that resolve the Mac's Bonjour TXT tag.
    /// The device checks its length before it saves anything.
    var recognitionKey: String?
    /// Not ok: "code", "closed", "expired", "stopped", "busy" or "declined".
    var reason: String?
    /// With "busy": seconds until the Mac takes another proof. Carried so
    /// the one bounded retry waits the hinted delay instead of hitting the
    /// same busy window again (upstream clamps it to 0.2–10 s).
    var retryAfter: Double?
    /// ok, after a kind 19 with `compare`: true once the Mac's person and the
    /// device's both accepted the comparison's six digits. Only then does the
    /// Mac trust the device's key.
    var compared: Bool?
    /// With reason "pake": base64url(Yb), the Mac's PAKE message.
    var pake: String?
    /// With "code": the wrong proofs the window still takes.
    var triesLeft: Int?
    /// Not ok: the Mac's own words for a reason this device does not know.
    var message: String?

    init(ok: Bool, proof: String? = nil, macID: String? = nil, name: String? = nil,
         recognitionKey: String? = nil, reason: String? = nil, compared: Bool? = nil,
         retryAfter: Double? = nil, pake: String? = nil, triesLeft: Int? = nil,
         message: String? = nil) {
        self.ok = ok; self.proof = proof; self.macID = macID; self.name = name
        self.recognitionKey = recognitionKey; self.reason = reason; self.compared = compared
        self.retryAfter = retryAfter; self.pake = pake; self.triesLeft = triesLeft; self.message = message
    }

    static let declined = "declined"
    static let pake = "pake"
}

// MARK: - Session hello

/// Kind 23: the first message of every session connection, before anything
/// else, so a host can judge the device before it sends it anything. Never on
/// a pairing connection. Every field is optional: `{}` decodes. Public: the
/// mirror transport constructs it for `sendHello`.
public struct SessionHello: Codable, Sendable, Equatable {
    public var appVersion: String?
    public var build: String?
    /// The JSON key is "protocol".
    public var `protocol`: Int?
    public var device: String?

    public init(appVersion: String? = nil, build: String? = nil, protocol version: Int? = nil, device: String? = nil) {
        self.appVersion = appVersion; self.build = build; self.protocol = version; self.device = device
    }

    enum CodingKeys: String, CodingKey {
        case appVersion, build
        case `protocol` = "protocol"
        case device
    }
}
