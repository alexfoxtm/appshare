import Foundation
import StreamProtocol

/// AppShare's screen sign-in (ScreenSignIn), authentication only: the relay's view of the RFB handshake between the
/// device's own RFB client (bundled noVNC) and macOS's Screen Sharing on 127.0.0.1:5900. It understands every byte
/// it passes and passes only this, in this order:
///
/// 1. Screen Sharing's version, which must be `RFB 003.889` or `RFB 003.008`; the device is told `RFB 003.008`.
/// 2. The device's version, which must be `RFB 003.008` exactly.
/// 3. Screen Sharing's security list, which must offer Apple's account authentication (type 30); the device is shown
///    `[30]` alone, never `None`, VNC password or any other type, so there is no weaker path and no fallback.
/// 4. The device's choice, which must be 30.
/// 5. Apple's Diffie-Hellman parameters (generator, key length 64…512, prime, Screen Sharing's public key).
/// 6. The device's 128-byte encrypted credential block and its public key, byte for byte: encrypted on the device to
///    Screen Sharing's key, so the relay can neither read nor make a credential.
/// 7. Screen Sharing's SecurityResult. A refusal is passed on with its (bounded) reason and ends the attempt: one try,
///    never a second on the same connection.
///
/// After a SecurityResult of 0 nothing more passes either way: no ClientInit, ServerInit, picture or input. The host
/// itself then sends Screen Sharing the one fixed, shared ClientInit (`hostClientInit`, the byte 1), so macOS attaches
/// its normal authenticated session, and consumes and discards Screen Sharing's ServerInit (fixed 24-byte header and a
/// name of at most 1024 bytes, never logged) and anything after it. It never asks for a picture, so none comes; the
/// device's own ClientInit is dropped. Success is `authenticated`, which is never an unlock: the relay keeps the socket
/// open and waits for macOS's own reading of the screen. Bytes out of turn are held (bounded) until their turn, and any
/// violation ends it.
///
/// Interactive (`interactive`, an `open` with body [1] on a session that negotiated `screenSignInDisplay` 1): the same
/// handshake and the same host ClientInit, but the ServerInit's size is kept (`serverSize`, never passed on) and what
/// Screen Sharing sends after it is handed to the host's own reader (`Output.screen`, ScreenSignInScreen) instead of
/// being discarded. The device still sees no RFB byte after the result.
///
/// Pure; checked with fake RFB peers and no credentials (Tests/checks/screen-sign-in).
struct ScreenSignInRFB {
    /// The relay's output for one piece of input: bytes for the other side, and whether the attempt ends.
    struct Output: Equatable {
        var toPeer = Data()
        var fail: ScreenSignIn.Reason?
        /// Interactive only: Screen Sharing's bytes after its ServerInit, for the host's screen reader alone.
        var screen = Data()
    }

    /// Whether the ServerInit's size is kept and what follows it handed on (`Output.screen`).
    let interactive: Bool
    /// Interactive only: the framebuffer size Screen Sharing's ServerInit reported. Never sent to the device.
    private(set) var serverSize: (width: Int, height: Int)?

    init(interactive: Bool = false) { self.interactive = interactive }

    enum Phase: Equatable {
        case serverVersion, clientVersion, securityTypes, clientChoice, ardParams, clientCredentials,
             securityResult, failureReason, authenticated, serverInit, attached, closed
    }

    static let serverVersions: Set<String> = ["RFB 003.889\n", "RFB 003.008\n"]
    static let deviceVersion = "RFB 003.008\n"
    static let appleAccountType: UInt8 = 30
    /// Apple's Diffie-Hellman key length bounds (Screen Sharing uses 128 bytes).
    static let keyLengths = 64...512
    /// The ARD credential block: a 64-byte account name and a 64-byte password field, AES-128 encrypted on the device.
    static let credentialBlock = 128
    static let maxReason = 1024
    static let maxName = 1024
    /// What either side may have sent ahead of its turn.
    static let maxBuffered = 4096

    private(set) var phase: Phase = .serverVersion
    private(set) var keyLength = 0
    private var server = [UInt8]()
    private var device = [UInt8]()

    /// Screen Sharing accepted the account. Not an unlock.
    var authenticated: Bool { phase == .authenticated || phase == .serverInit || phase == .attached }
    /// The host's ClientInit went and Screen Sharing's ServerInit was consumed: its session is attached.
    var attached: Bool { phase == .attached }
    /// What Screen Sharing sent after its ServerInit, discarded (it sends nothing unasked; counted for the checks).
    private(set) var discardedAfterInit = 0
    /// Whether Screen Sharing has answered with a version it may be (the relay then checks who answered).
    var serverAnswered: Bool { phase != .serverVersion }

    mutating func fromServer(_ data: Data) -> Output {
        guard phase != .closed else { return Output() }
        if phase == .attached {
            if interactive { return Output(screen: data) }
            discardedAfterInit &+= data.count; return Output()
        }
        // Before the host's ClientInit Screen Sharing has nothing to say: anything is a violation.
        if phase == .authenticated { return failed(.unavailable) }
        server.append(contentsOf: data)
        var out = progress()
        if interactive, phase == .attached, !server.isEmpty { out.screen = Data(server); server = [] }
        return out
    }

    /// After the SecurityResult of 0: the one ClientInit, shared, sent by the host itself, once.
    mutating func hostClientInit() -> Data? {
        guard phase == .authenticated else { return nil }
        phase = .serverInit
        return Data([1])
    }

    private mutating func failed(_ r: ScreenSignIn.Reason) -> Output {
        phase = .closed; server = []; device = []
        return Output(fail: r)
    }

    mutating func fromDevice(_ data: Data) -> Output {
        guard phase != .closed else { return Output() }
        // Anything the device sends after a successful authentication (its ClientInit) is dropped, never passed.
        guard !authenticated else { return Output() }
        device.append(contentsOf: data)
        return progress()
    }

    mutating func close() { phase = .closed; server = []; device = []; serverSize = nil }

    private mutating func progress() -> Output {
        var out = Output()
        while out.fail == nil, phase != .closed, phase != .authenticated, phase != .attached {
            let before = (phase, server.count, device.count)
            step(&out)
            if out.fail == nil, (phase, server.count, device.count) == before { break }
        }
        if authenticated { device = [] }
        if out.fail == nil, phase == .authenticated, !server.isEmpty { out.fail = .unavailable }   // spoke before ClientInit
        let heldServer = interactive && phase == .attached ? 0 : server.count   // handed on whole as `Output.screen`
        if out.fail == nil, heldServer > Self.maxBuffered || device.count > Self.maxBuffered { out.fail = .denied }
        if out.fail != nil { phase = .closed; server = []; device = [] }
        return out
    }

    private static func take(_ buf: inout [UInt8], _ n: Int) -> [UInt8]? {
        guard buf.count >= n else { return nil }
        let head = Array(buf[0..<n])
        buf.removeFirst(n)
        return head
    }

    private mutating func step(_ out: inout Output) {
        switch phase {
        case .serverVersion:
            guard let v = Self.take(&server, 12) else { return }
            guard Self.serverVersions.contains(String(decoding: v, as: UTF8.self)) else { out.fail = .unavailable; return }
            out.toPeer.append(contentsOf: Array(Self.deviceVersion.utf8))
            phase = .clientVersion
        case .clientVersion:
            guard let v = Self.take(&device, 12) else { return }
            guard String(decoding: v, as: UTF8.self) == Self.deviceVersion else { out.fail = .denied; return }
            out.toPeer.append(contentsOf: v)
            phase = .securityTypes
        case .securityTypes:
            guard let n = server.first else { return }
            if n == 0 { out.fail = .unavailable; return }      // refused before any type; its reason is not passed
            guard let list = Self.take(&server, 1 + Int(n)) else { return }
            guard list.dropFirst().contains(Self.appleAccountType) else { out.fail = .unavailable; return }
            out.toPeer.append(contentsOf: [1, Self.appleAccountType])
            phase = .clientChoice
        case .clientChoice:
            guard let c = Self.take(&device, 1) else { return }
            guard c[0] == Self.appleAccountType else { out.fail = .denied; return }
            out.toPeer.append(contentsOf: c)
            phase = .ardParams
        case .ardParams:
            guard server.count >= 4 else { return }
            let len = Int(server[2]) << 8 | Int(server[3])
            guard Self.keyLengths.contains(len) else { out.fail = .unavailable; return }
            guard let p = Self.take(&server, 4 + 2 * len) else { return }
            keyLength = len
            out.toPeer.append(contentsOf: p)
            phase = .clientCredentials
        case .clientCredentials:
            guard let c = Self.take(&device, Self.credentialBlock + keyLength) else { return }
            out.toPeer.append(contentsOf: c)
            phase = .securityResult
        case .securityResult:
            guard let r = Self.take(&server, 4) else { return }
            out.toPeer.append(contentsOf: r)
            phase = r == [0, 0, 0, 0] ? .authenticated : .failureReason
        case .failureReason:
            guard server.count >= 4 else { return }
            let len = Int(server[0]) << 24 | Int(server[1]) << 16 | Int(server[2]) << 8 | Int(server[3])
            guard len <= Self.maxReason else { out.fail = .denied; return }
            guard let r = Self.take(&server, 4 + len) else { return }
            out.toPeer.append(contentsOf: r)
            out.fail = .denied
        case .serverInit:
            // Never passed on: the device sees no size, format or name of this Mac's screen.
            guard server.count >= 24 else { return }
            let nameLength = Int(server[20]) << 24 | Int(server[21]) << 16 | Int(server[22]) << 8 | Int(server[23])
            guard nameLength <= Self.maxName else { out.fail = .unavailable; return }
            guard server.count >= 24 + nameLength else { return }
            let width = Int(server[0]) << 8 | Int(server[1]), height = Int(server[2]) << 8 | Int(server[3])
            server.removeFirst(24 + nameLength)
            phase = .attached
            if interactive {
                serverSize = (width, height)   // what follows stays in `server` for `Output.screen`
            } else {
                discardedAfterInit = server.count
                server = []
            }
        case .authenticated, .attached, .closed:
            return
        }
    }
}
