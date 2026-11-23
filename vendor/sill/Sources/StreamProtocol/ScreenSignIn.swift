import Foundation

/// AppShare: signing in at this user's own locked Mac from a paired device, through macOS's own Screen Sharing
/// (Apple's `com.apple.screensharing` on 127.0.0.1:5900) relayed over the pinned session. The device runs the
/// RFB client itself (bundled noVNC, Apple ARD authentication, type 30): the account name and password are
/// encrypted on the device to Screen Sharing's own Diffie-Hellman key. The interactive display carries the user's
/// subsequent keystrokes over the paired channel to the authenticated Screen Sharing socket. Only macOS's console
/// state establishes an unlock.
///
/// Negotiation (docs/COMPATIBILITY.md): a device says `Hello.screenSignIn` 1. A host then puts a lowercase UUID in
/// `WindowList.screenSignIn` only to that paired, encrypted session, only while this user's own session is on the
/// console with its screen locked (never another user, the login window or nobody on the console), and only for
/// that connection and that lock reading's revision. A device sends kind 206 only after a person tapped Sign In,
/// only with the token its newest list carries, and drops it the moment a list arrives without it.
///
/// Kind 206 (binary, both ways): `op` (1 byte), then the token as 36 lowercase ASCII characters, then the body.
/// - 1 `open` device → host: empty for authentication, [1] for the offered interactive display,
///   or [2] for the offered display with a foreground one-window handoff.
/// - 2 `ready` host → device: Apple's Screen Sharing answered. Empty unless `Hello.screenSignInAccount` was 1,
///   in which case the body's 1…63 UTF-8 bytes hold the console's short account name without control characters.
///   RFB bytes follow as `data`.
/// - 3 `data`  both ways, 1…65536 bytes of the RFB stream.
/// - 4 `close` both ways, empty: the channel is over; nothing more of this token is sent.
/// - 5 `error` host → device, one of `ScreenSignIn.Reason` as UTF-8 (`unavailable|busy|timeout|denied|closed|locked`);
///   the channel is over.
/// - 6 `ack`   both ways, empty: the one `data` outstanding in that direction was delivered.
/// - 7 `picture` host → device: a bounded JPEG during an authenticated interactive attempt. Shares the host DATA ACK.
/// - 8 `interaction` device → host: one manual key or normalized pointer event for Apple's authenticated RFB session.
/// - 9 `handoff` host → device: stop displaying and controlling the desktop. Only the authenticated socket is retained.
/// - 10 `release`, 11 `renew` device → host: close or renew this foreground device's existing handoff. All three bodies are empty.
public enum ScreenSignIn {
    /// The generation a device says in `Hello.screenSignIn`.
    public static let generation = 1
    /// The generation a device says in `Hello.screenSignInAccount`.
    public static let accountGeneration = 1
    public static let displayGeneration = 1
    public static let handoffGeneration = 1
    /// The generation a device says in `Hello.screenSignInFeedback`.
    public static let feedbackGeneration = 1
    /// The ARD account field holds 64 bytes including its NUL terminator.
    public static let maxAccountBytes = 63
    /// The fixed token length: a UUID in lowercase ASCII.
    public static let tokenLength = 36
    /// The most RFB bytes one `data` carries.
    public static let maxData = 65_536
    public static let maxPictureBytes = 262_144
    public static let maxDevicePayloadBytes = 1 + tokenLength + maxData
    public static let maxPayloadBytes = 1 + tokenLength + maxPictureBytes
    /// The longest `error` body.
    public static let maxReasonBytes = 32

    public enum Op: UInt8, Sendable, Equatable, CaseIterable {
        case open = 1, ready = 2, data = 3, close = 4, error = 5, ack = 6, picture = 7, interaction = 8
        case handoff = 9, release = 10, renew = 11

        /// The interactive display sends pictures toward the device and manual input toward the host.
        public var fromDevice: Bool {
            switch self {
            case .open, .data, .close, .ack, .interaction, .release, .renew: return true
            case .ready, .error, .picture, .handoff: return false
            }
        }
        public var fromHost: Bool {
            switch self {
            case .ready, .data, .close, .error, .ack, .picture, .handoff: return true
            case .open, .interaction, .release, .renew: return false
            }
        }
    }

    /// Why a host ended a sign-in (`error`'s body). Frozen; a device shows its own words for each.
    public enum Reason: String, Sendable, Equatable, CaseIterable {
        /// Screen Sharing is not on, not Apple's, or does not offer Apple's account sign-in; or this Mac
        /// cannot vouch that it would show this user's own lock screen.
        case unavailable
        /// Another sign-in is under way.
        case busy
        /// Nothing came in time (opening, the handshake, or a peer that stopped acknowledging).
        case timeout
        /// Screen Sharing refused the account, or the device sent something the relay does not allow.
        case denied
        /// The lock ended, the session moved, the offer was withdrawn, or the Mac stopped.
        case closed
        /// Screen Sharing accepted the account, but macOS did not unlock within the wait: the Mac is still locked.
        /// Never an unlock; the device offers to try again with the list's next token.
        case locked
    }

    public struct Frame: Equatable, Sendable {
        public var op: Op
        public var token: String
        public var body: Data

        public init(op: Op, token: String, body: Data = Data()) {
            self.op = op; self.token = token; self.body = body
        }

        public static func error(_ reason: Reason, token: String) -> Frame {
            Frame(op: .error, token: token, body: Data(reason.rawValue.utf8))
        }

        /// The error's reason; nil for another op or an unknown word.
        public var reason: Reason? {
            guard op == .error else { return nil }
            return Reason(rawValue: String(decoding: body, as: UTF8.self))
        }

        /// The console account's short name in an opted-in `ready` frame.
        public var accountName: String? {
            guard op == .ready, (1...ScreenSignIn.maxAccountBytes).contains(body.count) else { return nil }
            let name = String(decoding: body, as: UTF8.self)
            guard body.elementsEqual(name.utf8),
                  name.unicodeScalars.allSatisfy({ $0.properties.generalCategory != .control }) else { return nil }
            return name
        }

        public var handoffOpen: Bool { op == .open && body.count == 1 && body.first == 2 }
        public var interactiveOpen: Bool { op == .open && body.count == 1 && (body.first == 1 || body.first == 2) }

        public func encoded() -> Data {
            var d = Data(capacity: 1 + ScreenSignIn.tokenLength + body.count)
            d.append(op.rawValue)
            d.append(contentsOf: Array(token.utf8))
            d.append(body)
            return d
        }

        /// A well-formed frame: a known op, a lowercase UUID token, and the body its op allows.
        public static func decode(_ payload: Data) -> Frame? {
            let headerLength = 1 + ScreenSignIn.tokenLength
            guard (headerLength...ScreenSignIn.maxPayloadBytes).contains(payload.count),
                  let first = payload.first, let op = Op(rawValue: first) else { return nil }
            let tokenBytes = payload.dropFirst().prefix(ScreenSignIn.tokenLength)
            guard let token = String(bytes: tokenBytes, encoding: .ascii), ScreenSignIn.isToken(token) else { return nil }
            let body = Data(payload.dropFirst(headerLength))
            let frame = Frame(op: op, token: token, body: body)
            return frame.bodyIsValid ? frame : nil
        }

        public var bodyIsValid: Bool {
            switch op {
            case .open: return body.isEmpty || interactiveOpen
            case .close, .ack, .handoff, .release, .renew: return body.isEmpty
            case .ready: return body.isEmpty || accountName != nil
            case .picture:
                return (4...ScreenSignIn.maxPictureBytes).contains(body.count)
                    && body.starts(with: [0xff, 0xd8]) && body.suffix(2).elementsEqual([0xff, 0xd9])
            case .interaction: return ScreenSignIn.validInteraction(body)
            case .data: return (1...ScreenSignIn.maxData).contains(body.count)
            case .error: return body.count <= ScreenSignIn.maxReasonBytes && reason != nil
            }
        }
    }

    /// Pointer coordinates span 0…65535 on each axis. Only the primary button and keys used at sign-in are allowed.
    public static func validInteraction(_ bytes: Data) -> Bool {
        switch (bytes.first, bytes.count) {
        case (5, 6):
            return bytes.dropFirst().first.map { $0 <= 1 } == true
        case (4, 8):
            let header = bytes.prefix(4)
            guard header.elementsEqual([4, 0, 0, 0]) || header.elementsEqual([4, 1, 0, 0]) else { return false }
            let key = bytes.suffix(4).reduce(UInt32.zero) { ($0 << 8) | UInt32($1) }
            switch key {
            case 0x20...0x7e, 0xa0...0xff, 0xff08, 0xff09, 0xff0d, 0xff1b, 0xffff,
                 0xff50...0xff58, 0xff8d, 0xffe1...0xffe2: return true
            case 0x01000100...0x0110ffff: return Unicode.Scalar(key - 0x01000000) != nil
            default: return false
            }
        default: return false
        }
    }

    /// A lowercase, hyphenated UUID of exactly 36 ASCII characters.
    public static func isToken(_ s: String) -> Bool {
        guard s.utf8.count == tokenLength, s == s.lowercased(), let u = UUID(uuidString: s) else { return false }
        return u.uuidString.lowercased() == s
    }
}
